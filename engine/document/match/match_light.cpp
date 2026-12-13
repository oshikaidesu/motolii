#include "document/match/match_light.h"

#include <math/vec3.h>

#include <cmath>
#include <string>

#include "document/card_table.h"
#include "document/document.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/value_at.h"
#include "document/match/rebuild.h"
#include "stage/render/render_stage.h"

namespace motolii {

using filament::math::float3;

void match_light(LayerBuild& build) {
  Stage& s = build.s;
  DocShownLayer& made = build.made;
  const std::string &file = build.file, &fill = build.fill;
  const float3 colour = build.colour;
  std::string& why = build.why;
  if (!doc_among("sun point spot", file.c_str()))
    why = "a light is a sun, a point or a spot";
  else {
    // Dynamic light parameters (falloff, shadows, shadow_softness,
    // contact_shadows, light_group) are evaluated live in evaluate_lights so
    // animating them never rebuilds the light entity.
    StageLightState st;
    st.type = file == "sun"    ? StageLightType::Sun
              : file == "spot" ? StageLightType::Spot
                               : StageLightType::Point;
    st.color = fill.empty() ? float3{1.f} : colour;
    {
      DocBuildTrackPause pause(build.d.build_track);
      st.shadowSoftness = (float)build.number("shadow_softness", 0);
      st.contactShadows = build.number("contact_shadows", 0) > 0.5;
      st.castShadows = build.number("shadows", 0) > 0.5;
      if (st.type != StageLightType::Sun)
        st.falloff = (float)build.number("falloff", 10);
      st.lightGroup = (int)std::lround(build.number("light_group", 0));
    }
    made.light = stage_create_light(s, st);
    // The light enters the scenes only when it is on.
    made.in = false;
  }
}

}  // namespace motolii
