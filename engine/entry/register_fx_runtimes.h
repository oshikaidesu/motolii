#ifndef MOTOLII_ENTRY_REGISTER_FX_RUNTIMES_H_
#define MOTOLII_ENTRY_REGISTER_FX_RUNTIMES_H_

// Registers all built-in community effect runtimes (Worker, Vision, AE Plugin,
// AviUtl2, Three.js Solid) with the FxRuntimeProvider registry. Idempotent and
// thread-safe.

namespace motolii {

void register_builtin_fx_runtimes();

}  // namespace motolii

#endif  // MOTOLII_ENTRY_REGISTER_FX_RUNTIMES_H_
