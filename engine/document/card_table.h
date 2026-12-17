#ifndef MOTOLII_DOCUMENT_CARD_TABLE_H_
#define MOTOLII_DOCUMENT_CARD_TABLE_H_
// card_table.h: the cards a layer's properties are grouped in.

#include <string>
#include <string_view>

#include "core/layer_traits.h"

namespace motolii {

// The cards a user sees a layer's values on, besides where the layer is and its
// fill: a title and the values on it, in the order shown. A layer is shown
// those of them its kind has. `kindsMask` (0 = all) filters by compile-time
// LayerKindMask without string parsing; `when`/`is` filters by dynamic property
// value (leading "!" negates, "!" alone means unset). `added`: hidden under
// More until set/keyed or requested. `later`: placed below effect cards.
// `stageDriven`: when false, properties stay exposed even if single-frame
// rendering does not touch them. `excludeNull`: hides the card on null groups.
// `optionalForKinds`: kinds for which the card starts under More until set.
struct DocCard {
  const char* title;
  const char* names;
  const char* when = nullptr;
  const char* is = nullptr;
  bool added = false;
  bool later = false;
  core::LayerKindMask kindsMask = 0;
  bool stageDriven = true;
  bool excludeNull = false;
  core::LayerKindMask optionalForKinds = 0;
};

inline const DocCard doc_cards[] = {
    // Group application mode ("composite" vs "each") and non-hierarchical linked
    // members sit above Transform on Group layers so the Group card is naturally first.
    {"Group", "group_apply group_mask group_links stagger stagger_mode stagger_from",
     "shape", "null", false, false, 0, false},
    {"Transform",
     "space post_process parent anchor_x anchor_y anchor_z x y z scale_x "
     "scale_y scale_z rotate_x rotate_y rotate opacity",
     nullptr, nullptr, false, false, core::kMaskPlaced},
    {"Camera", "target distance perspective depth_blur focus", nullptr, nullptr,
     false, false, core::kMaskCamera},
    {"Blending", "blend clip clip_matte clip_invert clip_feather"},
    {"Text",
     "text text_styles file size letter_spacing line_spacing align split "
     "italic writing metrics kinsoku hanging hyphens auto_fit text_locale "
     "font_features font_palette tab_stops box_shape avoid_shape avoid_pad "
     "text_bg text_bg_mode text_bg_pad_x text_bg_pad_y text_bg_radius "
     "wrap wrap_at copy_on copy_on_offset copy_on_fit "
     "text_clip text_pivot stagger stagger_mode stagger_from",
     nullptr, nullptr, false, false, core::kMaskText},
    {"Fill",
     "fill fill_media gradient gradient_angle gradient_scale gradient_spread "
     "gradient_blend stroke stroke_width stroke_align cap join dash dash_gap "
     "dash_offset",
     nullptr, nullptr, false, false, 0, true, false, core::kMaskImage},
    {"Shine", "emissive", nullptr, nullptr, true, true,
     static_cast<core::LayerKindMask>(~core::kMaskSolid)},
    {"Audio", "volume beats audio_fx", nullptr, nullptr, false, false,
     core::kMaskVideo, false},
    {"Data", "data_file data_row", nullptr, nullptr, true},
    {"Playback", "marker animation", nullptr, nullptr, true, false,
     core::kMaskImage | core::kMaskSolid},
    {"Time Remap", "time_remap time_remap_loop frame_rate", nullptr, nullptr, true},
    {"Drawing", "cel", "cel", "!0", false, false, 0, false},
    {"Paths",
     "shape points inner path_ops path_smooth path_falloff round bloat offset "
     "zigzag zigzag_ridges zigzag_smooth trim trim_begin trim_offset morph "
     "morph_to morph_steps resample rough rough_detail rough_seed voxel "
     "fill_rule trail trail_length",
     nullptr, nullptr, false, false, core::kMaskSheet, true, true,
     core::kMaskImage | core::kMaskText},
    {"Parent", "parent_rotate parent_size roll roll_radius", "parent", "!0",
     false, false, 0, false},
    {"Element", "retime retime_in retime_out", "shape", "null", false, false,
     0, false},
    {"Connect", "connect connect_to connect_reach", nullptr, nullptr, true,
     false, 0, false},
    {"Line", "heads head_shape head_start head_size", nullptr, nullptr, true},
    {"Bevel", "bevel bevel_depth bevel_color bevel_metallic bevel_roughness",
     nullptr, nullptr, true},
    {"Side",
     "side_color side_metallic side_roughness back_color back_metallic "
     "back_roughness",
     nullptr, nullptr, true},
    {"Surface",
     "shading tone_mapping metallic roughness reflectance clear_coat "
     "clear_coat_roughness sheen anisotropy thickness emissive",
     "shading", "unlit lit cloth subsurface shadow_catcher holdout", true},
    {"Glass", "shading ior dispersion swim dark vivid", "shading",
     "glass filament_glass"},
    {"Lacquer", "shading metallic", "shading", "lacquer"},
    {"Bubble", "shading vivid", "shading", "bubble"},
    {"Lit", "light_group", nullptr, nullptr, true, false, core::kMaskSolid},
    {"Light",
     "intensity falloff cone shadows shadow_softness contact_shadows "
     "light_group sun_size sun_halo",
     nullptr, nullptr, false, false, core::kMaskLight},
    {"Room",
     "room hdr_file environment environment_rotate tone_mapping behind "
     "background background_gradient background_angle gradient_blend "
     "background_media",
     nullptr, nullptr, false, false, core::kMaskStage | core::kMaskEnvironment,
     false},
    {"Datamosh", "mosh_with mosh_at", nullptr, nullptr, true, false, 0, false},
    {"Points", "dissolve grain", nullptr, nullptr, true},
    {"Lighting",
     "room hdr_file environment environment_rotate use_scene_lights "
     "depth_composite",
     nullptr, nullptr, true, true, core::kMaskVisible, false},
};
// Returns true if `one` is a whole word of the space separated list `words`.
inline bool doc_among(std::string_view words, std::string_view one) {
  if (one.empty()) return false;
  size_t pos = 0;
  while (pos < words.size()) {
    while (pos < words.size() && words[pos] == ' ') ++pos;
    const size_t end = words.find(' ', pos);
    const std::string_view token =
        end == std::string_view::npos ? words.substr(pos)
                                      : words.substr(pos, end - pos);
    if (token == one) return true;
    if (end == std::string_view::npos) break;
    pos = end + 1;
  }
  return false;
}

}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_CARD_TABLE_H_
