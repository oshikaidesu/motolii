#ifndef MOTOLII_STAGE_EFFECTS_VIEWER_SETTINGS_H_
#define MOTOLII_STAGE_EFFECTS_VIEWER_SETTINGS_H_
// Filament viewer JSON settings file parameter reader/writer.
#include <cstddef>
#include <functional>
#include <string>
#include <vector>

#include "community/quickjs/script.h"

namespace motolii {

bool viewer_is(const std::string& file);
std::vector<ScriptParameter> viewer_parameters(const std::string& file);
std::string viewer_said(const std::string& file,
                        const std::vector<ScriptParameter>& parameters,
                        const std::function<double(size_t)>& now);

}  // namespace motolii

#endif  // MOTOLII_STAGE_EFFECTS_VIEWER_SETTINGS_H_
