// Implements gpu_interop.h.
#include "gpu_interop.h"

#include <backend/platforms/WebGPUPlatform.h>
#include <filament/Engine.h>
#include <webgpu/webgpu.h>

#include <atomic>
#include <chrono>
#include <cstring>
#include <memory>
#include <thread>

#include "details/Engine.h"

namespace interop {
using namespace filament;

static backend::WebGPUPlatform* platform(Engine* engine) {
  return engine && engine->getBackend() == backend::Backend::WEBGPU
             ? static_cast<backend::WebGPUPlatform*>(engine->getPlatform())
             : nullptr;
}
void* device(Engine* engine) {
  backend::WebGPUPlatform* p = platform(engine);
  return p ? p->getDevice().Get() : nullptr;
}
void* instance(Engine* engine) {
  backend::WebGPUPlatform* p = platform(engine);
  return p ? p->getInstance().Get() : nullptr;
}
void on_driver(Engine* engine, std::function<void()> work) {
  downcast(engine)->getDriverApi().queueCommand(std::move(work));
}
void submit(Engine* engine) { downcast(engine)->getDriverApi().flush(); }

bool validate_wgsl(Engine* engine, const char* wgsl, std::string* why) {
  if (!wgsl || !*wgsl) {
    if (why) *why = "empty WGSL shader";
    return false;
  }
  WGPUDevice dev = (WGPUDevice)interop::device(engine);
  WGPUInstance inst = (WGPUInstance)interop::instance(engine);
  if (!dev || !inst) return true;
  struct Said {
    std::atomic<bool> done{false};
    bool ok = false;
    std::string message;
  };
  auto said = std::make_shared<Said>();
  // Keep a heap-allocated shared_ptr alive across any delayed Dawn callback to
  // prevent UAF on timeout.
  auto* cb_holder = new std::shared_ptr<Said>(said);
  interop::on_driver(engine, [&] {
    wgpuDevicePushErrorScope(dev, WGPUErrorFilter_Validation);
    WGPUShaderSourceWGSL code{};
    code.chain.sType = WGPUSType_ShaderSourceWGSL;
    code.code = {wgsl, WGPU_STRLEN};
    WGPUShaderModuleDescriptor built{};
    built.nextInChain = &code.chain;
    WGPUShaderModule module = wgpuDeviceCreateShaderModule(dev, &built);
    WGPUPopErrorScopeCallbackInfo told{};
    told.mode = WGPUCallbackMode_AllowProcessEvents;
    told.callback = [](WGPUPopErrorScopeStatus, WGPUErrorType type,
                       WGPUStringView message, void* to, void*) {
      auto* holder = static_cast<std::shared_ptr<Said>*>(to);
      Said& s = **holder;
      s.ok = type == WGPUErrorType_NoError;
      if (!s.ok && message.data)
        s.message.assign(message.data, message.length == WGPU_STRLEN
                                           ? std::strlen(message.data)
                                           : message.length);
      s.done.store(true, std::memory_order_release);
      delete holder;
    };
    told.userdata1 = cb_holder;
    wgpuDevicePopErrorScope(dev, told);
    for (int i = 0; i < 40000 && !said->done.load(std::memory_order_acquire);
         ++i) {
      wgpuInstanceProcessEvents(inst);
      if (!said->done.load(std::memory_order_acquire))
        std::this_thread::sleep_for(std::chrono::microseconds(50));
    }
    if (module) wgpuShaderModuleRelease(module);
  });
  engine->flushAndWait();
  if (!said->done.load(std::memory_order_acquire)) {
    if (why) *why = "shader validation timed out";
    return false;
  }
  if (!said->ok && why) *why = said->message;
  return said->ok;
}
}  // namespace interop
