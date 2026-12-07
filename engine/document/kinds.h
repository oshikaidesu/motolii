#ifndef MOTOLII_DOCUMENT_KINDS_H_
#define MOTOLII_DOCUMENT_KINDS_H_
// The kinds of layer and the named values (properties) a layer can have.
// 詳細: docs/design/document_model.md

namespace motolii {

inline const char* const doc_kinds =
    "video image text solid shape camera light environment";
inline const char* const doc_visible_kinds = "video image text solid shape";
inline const char* const doc_placed_kinds =
    "video image text solid shape camera light behaviour";
inline const char* const doc_sheet_kinds = "text shape image";
inline const char* const doc_sheet_solid_kinds = "image text shape solid";
inline const char* const doc_video_sheet_kinds = "video image text shape";
inline const char* const doc_relations = "relate";
inline const char* const doc_shapes = "ring gem cube ball sketch";
// open: low and high only say how far the control goes; a typed value beyond
// them is accepted.
struct DocValue {
  const char* name;
  const char* kinds;
  double low, high;
  bool moves;
  const char* words;
  bool open = false;
};
inline const DocValue doc_values[] = {
    // For a group, z is how far its layers spread when it is expanded.
    {"x", doc_placed_kinds, -1e4, 1e4, true, nullptr},
    {"y", doc_placed_kinds, -1e4, 1e4, true, nullptr},
    {"z", doc_kinds, -1e4, 1e4, true, nullptr},
    // For a relation, rotate is added to each of its layers in turn.
    {"rotate", doc_placed_kinds, -1e6, 1e6, true, nullptr},
    {"rotate_x", doc_placed_kinds, -1e6, 1e6, true, nullptr},
    {"rotate_y", doc_placed_kinds, -1e6, 1e6, true, nullptr},
    // scale_z is thickness; 0 closes it to a sheet (see deep.glsl).
    {"scale_x", doc_visible_kinds, -1e4, 1e4, true, nullptr},
    {"scale_y", doc_visible_kinds, -1e4, 1e4, true, nullptr},
    {"scale_z", doc_visible_kinds, -1e4, 1e4, true, nullptr},
    // A JS file giving each copy's position (script_runner.h). Header params
    // become layer values named js_<param>. For stage: a .wgsl screen effect.
    {"script",
     "video image text shape solid stage camera light behaviour", 0, 0, false,
     ""},
    // .wgsl effects stacked on the layer. Camera fx are motions only.
    {"fx", "video image text shape solid camera", 0, 0, false, ""},
    // Titles of turned-off effects, separated by ";". Values are kept.
    {"fx_off", "video image text shape solid camera", 0, 0, false, ""},
    // The layer that stage effects follow in place of a mouse. 0 = none.
    {"follow", "stage", 0, 1e9, false, nullptr},
    {"size", "video image text solid shape behaviour", 1e-3, 1e4, true,
     nullptr},
    {"anchor_x", doc_visible_kinds, -100, 100, true, nullptr},
    {"anchor_y", doc_visible_kinds, -100, 100, true, nullptr},
    {"anchor_z", doc_visible_kinds, -100, 100, true, nullptr},
    // target: layer ID the camera's frame locks onto (0 = free).
    // distance: camera pullback from its frame as a multiple of kStageBack.
    {"target", "camera", 0, 1e9, true, nullptr},
    {"distance", "camera", 0.05, 100, true, nullptr},
    {"focal_length", "camera", 1, 400, true, nullptr},
    // focus: distance to sharp plane (0 = where it looks). aperture: f-number
    // (0 = everything sharp). blur_level: multiplier on the lens blur.
    {"focus", "camera", 0, 1e4, true, nullptr},
    {"aperture", "camera", 0, 64, true, nullptr},
    {"blur_level", "camera", 0, 100, true, nullptr},
    {"opacity", "video image text shape solid behaviour", 0, 1, true, nullptr},
    {"clip", doc_visible_kinds, 0, 1, false, nullptr},
    // Clipped by the flat layer before it (the render code's matte).
    // clip_matte: alpha or luma. clip_feather: edge softness in screen points.
    {"group_mask", "shape", 0, 0, false, "none mask exclude"},
    {"clip_matte", doc_visible_kinds, 0, 0, false, "alpha luma"},
    {"clip_invert", doc_visible_kinds, 0, 1, false, nullptr},
    {"clip_feather", doc_visible_kinds, 0, 500, true, nullptr},
    {"solo", doc_kinds, 0, 1, false, nullptr},
    {"lock", doc_kinds, 0, 1, false, nullptr},
    {"visible", doc_placed_kinds, 0, 1, false, nullptr},
    {"order", doc_kinds, -1e9, 1e9, false, nullptr},
    {"wide", "shape", 1e-3, 1e3, true, nullptr},
    // points sets corner count (3 = triangle, 4 = quad, inner > 0 = star; squircle p = 0.1..40).
    {"shape", "shape", 0, 0, false,
     "rect circle polygon star line null ring arc arrow squircle cog path "
     "spiral chamfer wave"},
    // Crop as a share of width/height. Implemented via Filament's scissor.
    {"points", "shape", 0.1, 360, true, nullptr},
    {"inner", "shape", 0, 1, true, nullptr},
    {"round", "shape text image", 0, 0.5, true, nullptr},
    {"crop_left", doc_visible_kinds, 0, 0.95, true, nullptr},
    {"crop_top", doc_visible_kinds, 0, 0.95, true, nullptr},
    {"crop_right", doc_visible_kinds, 0, 0.95, true, nullptr},
    {"crop_bottom", doc_visible_kinds, 0, 0.95, true, nullptr},
    {"start", doc_kinds, 0, 1e6, false, nullptr},
    {"duration", doc_kinds, 1e-3, 1e6, false, nullptr},
    {"begin", doc_video_sheet_kinds, 0, 1e6, false, nullptr},
    {"speed", doc_visible_kinds, -100, 100, true, nullptr},
    {"keyed", "video", 0, 1, false, nullptr},
    // Keyed own-time (doc_own_time). loop: what happens past the last keyframe.
    {"time_remap", doc_visible_kinds, 0, 1e6, true, nullptr},
    {"time_remap_loop", doc_visible_kinds, 0, 0, false,
     "none cycle pingpong offset"},
    // Below 0 means where the playhead was left.
    {"poster_at", "stage", -1, 1e6, false, nullptr},
    // 0 means to the end of the project.
    {"layer_length", "stage", 0, 3600, false, nullptr},
    // 0 = Auto (Half + FSR 1.0 when >16ms), 1 = Full, 2 = Half (FSR 1.0).
    {"ae_preview", "stage", 0, 2, false, nullptr},
    // 0 means no tempo. The timeline grid and 1D beat signals follow this.
    {"bpm", "stage", 0, 999, true, nullptr},
    {"bpm_from", "stage", 0, 1e6, false, nullptr},
    // For stage: project frame rate. For a layer: its own fps (0 = stage's).
    {"frame_rate", "video image text solid shape stage", 0, 240, false, nullptr,
     true},
    {"speed_hold", doc_visible_kinds, 0, 0, false, "start now end"},
    {"volume", "video", 0, 2, true, nullptr},
    // Beat detection threshold in dB. 0 shows none.
    {"beats", "video", 0, 60, false, nullptr},
    // Portable audio DSP chain or .af preset (media/audio_fx.h).
    {"audio_fx", "video", 0, 0, false, ""},
    // External CSV/JSON data file and keyframeable row cursor (document/scripts/data_bind.h).
    {"data_file", "video image text solid shape stage", 0, 0, false, ""},
    {"data_row", "video image text solid shape stage", 0, 1e6, true, nullptr,
     true},
    // Universal per-property signal pipe stack (docs/design/signals.md).
    {"signals", doc_visible_kinds, 0, 0, false, ""},
    // glTF BlendShape weights (0..1) on 3D solid layers.
    {"morph_1", "solid", 0, 1, true, nullptr},
    {"morph_2", "solid", 0, 1, true, nullptr},
    {"morph_3", "solid", 0, 1, true, nullptr},
    {"morph_4", "solid", 0, 1, true, nullptr},
    {"morph_5", "solid", 0, 1, true, nullptr},
    {"morph_6", "solid", 0, 1, true, nullptr},
    {"morph_7", "solid", 0, 1, true, nullptr},
    {"morph_8", "solid", 0, 1, true, nullptr},
    {"blend", doc_visible_kinds, 0, 0, false,
     "normal add multiply screen darken lighten overlay soft_light hard_light "
     "color_dodge color_burn difference exclusion hue saturation color "
     "luminosity linear_burn linear_light vivid_light pin_light darker_color "
     "lighter_color subtract divide"},
    {"file", "video image solid text", 0, 0, false, ""},
    {"shape", "solid", 0, 0, false, doc_shapes},
    {"text", "text", 0, 0, false, ""},
    // Format: "start count declarations" per line (community/css/text.h).
    {"text_styles", "text", 0, 0, false, ""},
    {"fill", "text solid shape light", 0, 0, false, ""},
    {"fill_media", "shape", 0, 0, false, ""},
    // Which drawing is shown by its file-name number. -1 = none.
    {"cel", "image", -1, 1e6, true, nullptr},
    // Named stretch of the source file. "all" = whole file.
    {"marker", "image", 0, 0, false, ""},
    {"name", doc_placed_kinds, 0, 0, false, ""},
    // "auto" picks a color by the layer's number.
    {"label", doc_kinds, 0, 0, false,
     "auto rose orange yellow lime green mint aqua sky blue periwinkle orchid "
     "magenta red tangerine azure teal"},
    // Linked element preset. See doc_element_add.
    {"element", doc_kinds, 0, 0, false, ""},
    // Re-timing (doc_element_clock).
    {"retime", doc_kinds, 0, 0, false,
     "freeze stretch loop loop_stretch blank"},
    {"retime_in", doc_kinds, 0, 1e6, false, nullptr},
    {"retime_out", doc_kinds, 0, 1e6, false, nullptr},
    {"element_length", doc_kinds, 0, 1e6, false, nullptr},
    // What an inserted element keeps of where it came from (doc_element_marks).
    {"element_at", doc_kinds, -1, 1e12, false, nullptr},
    {"element_part", doc_kinds, 0, 1e9, false, nullptr},
    {"element_text", "text", 0, 0, false, ""},
    {"animation", "solid", 0, 0, false, ""},
    // Color is its fill. It shines straight ahead of the way it is turned.
    {"intensity", "light", 0, 100, true, nullptr},
    {"falloff", "light", 0.01, 1000, true, nullptr},
    {"cone", "light", 1, 89, true, nullptr},
    {"shadows", "light", 0, 1, false, nullptr},
    // Filament's PCSS. 0 = crisp.
    {"shadow_softness", "light", 0, 1, true, nullptr},
    // Contact shadows: found on the image where the shadow map misses.
    {"contact_shadows", "light", 0, 1, false, nullptr},
    {"sun_size", "light", 0, 10, true, nullptr},
    {"sun_halo", "light", 0, 100, true, nullptr},
    // Group 1–7 lights only solids of that group. 0 lights group 0 and all.
    {"light_group", "light solid", 0, 7, false, nullptr},
    {"parent", doc_kinds, 0, 1e9, false, nullptr},
    // How much of its parent's rotation/size it takes: 0 none, 1 all, 2 twice.
    {"parent_rotate", doc_kinds, 0, 2, true, nullptr},
    {"parent_size", doc_kinds, 0, 2, true, nullptr},
    // Rolls like a wheel along x or y. Radius = half smaller side +
    // roll_radius.
    {"roll", doc_kinds, 0, 0, false, "x y"},
    {"roll_radius", doc_kinds, -1e3, 1e3, true, nullptr},
    // Point cloud (point_cloud.h). dissolve = scatter distance, grain = size.
    {"dissolve", "solid", 0, 100, true, nullptr},
    {"grain", "solid", 0.05, 20, true, nullptr},
    // Real datamosh (video_datamosh.h). mosh_at: the reference frame time.
    // mosh_with: the layer whose motion drives it. 0 = none.
    {"mosh", "video", 0, 1, false, nullptr},
    {"mosh_with", "video", 0, 1e9, false, nullptr},
    {"mosh_at", "video", 0, 1e6, false, nullptr},
    // 2d = screen-stuck. 2.5d = billboard facing viewer. 3d = turned by camera.
    // Default is 2.5d (doc_add writes it on a new layer).
    {"space", doc_visible_kinds, 0, 0, false, "2d 2.5d 3d"},
    // Whether the layer participates in stage camera post-processing (DOF, fog,
    // bloom, tone mapping). Defaults to 0 for 2d overlays and 1 for 2.5d/3d.
    {"post_process", doc_visible_kinds, 0, 1, false, nullptr},
    {"align", "text", 0, 1, true, nullptr},
    {"trim", "shape text", 0, 1, true, nullptr},
    // trim_offset slides the visible part along the path, in turns.
    {"trim_begin", "shape text", 0, 1, true, nullptr},
    {"trim_offset", "shape text", -1e3, 1e3, true, nullptr},
    // bloat: negative puckers in, positive bloats out (beyond ±1 flips petals).
    {"bloat", "shape text", -4, 4, true, nullptr},
    {"zigzag", "shape text", -10, 10, true, nullptr},
    {"zigzag_ridges", "shape text", 0, 100, true, nullptr},
    {"zigzag_smooth", "shape text", 0, 1, true, nullptr},
    // Offset as a share of height: positive = outward.
    {"offset", "shape text", -10, 10, true, nullptr},
    // Each copy is the previous one moved, rotated, and scaled by the same
    // amount. Layout is up to its script (e.g. shelves/create/repeats/).
    {"copies", doc_visible_kinds, 1, 1000, true, nullptr, true},
    {"stagger", doc_visible_kinds, 0, 1e3, true, nullptr},
    {"stagger_from", doc_visible_kinds, 0, 0, false,
     "start centre end edges"},
    // Colors as six hex digits each. One color colors all copies.
    {"copy_fill", doc_sheet_kinds, 0, 0, false, ""},
    {"copy_fill_way", doc_sheet_kinds, 0, 0, false, "ramp cycle"},
    // Height multiplier; anchor stays in place.
    {"tall", doc_sheet_kinds, 0, 1e3, true, nullptr},
    // Per-copy height multipliers, round-robin. "none" = all equal.
    {"copy_tall", doc_visible_kinds, 0, 0, false, ""},
    // 0 = first color, 1 = last. Set by a behavior (copy_fill_at_by).
    {"copy_fill_at", doc_sheet_kinds, 0, 1, true, nullptr},
    {"copy_opacity_end", doc_sheet_kinds, 0, 1, true, nullptr},
    // Copies laid on another shape's outline, turned to follow it.
    {"copy_on", doc_visible_kinds, 0, 1e9, false, nullptr},
    {"copy_on_offset", doc_visible_kinds, -1e4, 1e4, true, nullptr},
    // Copies join one-to-one with the other layer's copies. 0 = none.
    {"connect", "shape", 0, 1e9, false, nullptr},
    {"connect_to", "shape", 0, 1e9, false, nullptr},
    // Max join distance (stage units). 0 = sequential order only.
    {"connect_reach", "shape", 0, 1e4, true, nullptr},
    {"boolean", "shape", 0, 0, false, "union subtract intersect exclude"},
    // 0 = none.
    {"boolean_with", "shape", 0, 1e9, false, nullptr},
    // Re-walk the outline at this many points. 0 = as made.
    {"resample", "shape", 0, 2048, true, nullptr},
    // Non-destructive post-smoothing of the outline (0..1).
    {"path_smooth", "shape text image", 0, 1, true, nullptr},
    // Proportional joint falloff radius (share of path diagonal) when dragging path anchors.
    {"path_falloff", "shape", 0, 1, false, nullptr},
    // Snap to a grid of squares this large (share of height). 0 = as made.
    {"voxel", "shape", 0, 1, true, nullptr},
    // rough: displacement as share of height. rough_detail: point spacing.
    {"rough", "shape", 0, 0.5, true, nullptr},
    {"rough_detail", "shape", 0.005, 1, true, nullptr},
    {"rough_seed", "shape", 0, 1e6, true, nullptr},
    {"fill_rule", "shape", 0, 0, false, "nonzero evenodd"},
    // A behavior gives each copy of its connected layer a value, by copy number
    // and time. stagger: linear ramp min→max. oscillator: wave with frequency
    // (Hz), offset (share of wave), stagger (degrees between copies). noise:
    // smooth random. random: by seed.
    {"minimum", "behaviour", -1e6, 1e6, true, nullptr},
    {"maximum", "behaviour", -1e6, 1e6, true, nullptr},
    {"frequency", "behaviour", 0, 1000, true, nullptr},
    {"offset", "behaviour", -1e6, 1e6, true, nullptr},
    {"stagger", "behaviour", -1e6, 1e6, true, nullptr},
    {"seed", "behaviour", 0, 1e9, false, nullptr},
    // Snap to multiples of this (e.g. 90 = quarter turns). 0 = no snap.
    {"step", "behaviour", 0, 1e6, true, nullptr},
    // Falloff: inside `region` (any shape) the behavior works fully; outside,
    // not at all. falloff_soft fades over that many stage units.
    {"region", "behaviour", 0, 1e9, false, nullptr},
    {"falloff_soft", "behaviour", 0, 1e4, true, nullptr},
    {"falloff_invert", "behaviour", 0, 1, false, nullptr},
    // A relation is a behavior driven by a script (shelves/relations/). Its
    // params become layer values (js_<name>). strength: 0 = no effect, can
    // animate on/off without a jump.
    {"strength", "behaviour", 0, 1, true, nullptr},
    // Members by layer number; "_" = removed (keeps positions stable).
    {"members", "behaviour", 0, 0, false, ""},
    // Each member's previous relation (0 = none); this one starts from there.
    {"under", "behaviour", 0, 0, false, ""},
    // Each member's screen position when it joined, passed to the script as
    // `from` so it can add only the delta.
    {"from", "behaviour", 0, 0, false, ""},
    {"morph", "shape", 0, 1, true, nullptr},
    // trail: which layer to follow. trail_length: seconds of history.
    {"trail", "shape", 0, 1e9, false, nullptr},
    {"trail_length", "shape", 0.001, 60, true, nullptr},
    {"morph_to", "shape", 0, 1e9, false, nullptr},
    // Blend steps between source and target. 0 or 1 = none.
    {"morph_steps", "shape", 0, 64, true, nullptr},
    // Freehand strokes: "tool,width,x,y,pressure,..." separated by ";".
    // Tools: 0 pen, 1 brush, 2 fill, 3 eraser.
    {"drawing", "shape", 0, 0, false, ""},
    // SVG path data, in units of height from the center, y pointing down.
    {"path", "shape", 0, 0, false, ""},
    // Ordered path-operator stack ("round a1b2c3:zigzag d4e5f6:round").
    {"path_ops", "shape text image", 0, 0, false, ""},
    // Extra strokes outside the previous one. Each entry "<id>:" with values
    // keyed as "<id>:stroke" and "<id>:stroke_width" (stroke_put.h).
    {"strokes", doc_sheet_kinds, 0, 0, false, ""},
    {"stroke", doc_sheet_kinds, 0, 0, false, ""},
    {"stroke_width", doc_sheet_kinds, 0, 1000, true, nullptr},
    // Box width in multiples of line height (community/css/text.h).
    {"wrap", "text", 0, 0, false,
     "none character word smart ellipsis vertical"},
    {"wrap_at", "text", 0, 1000, true, nullptr},
    {"writing", "text", 0, 0, false, "horizontal vertical"},
    {"metrics", "text", 0, 0, false, "fixed proportional half_width"},
    {"kinsoku", "text", 0, 0, false, "normal strict loose none"},
    {"hanging", "text", 0, 1, false, nullptr},
    {"hyphens", "text", 0, 1, false, nullptr},
    {"auto_fit", "text", 0, 1, false, nullptr},
    {"text_locale", "text", 0, 0, false, "auto ja zh_hans zh_hant ko en"},
    {"font_features", "text", 0, 0, false, ""},
    {"font_palette", "text", 0, 32, false, nullptr},
    {"tab_stops", "text", 0, 0, false, ""},
    {"box_shape", "text", 0, 0, false, ""},
    {"avoid_shape", "text", 0, 0, false, ""},
    {"avoid_pad", "text", 0, 4, true, nullptr},
    {"text_bg", "text", 0, 0, false, ""},
    {"text_bg_mode", "text", 0, 0, false, "block line"},
    {"text_bg_pad_x", "text", 0, 3, true, nullptr},
    {"text_bg_pad_y", "text", 0, 3, true, nullptr},
    {"text_bg_radius", "text", 0, 2, true, nullptr},
    {"split", "text", 0, 0, false, "none letters words lines"},
    // Thousandths of an em (css-inline-3 range).
    {"letter_spacing", "text", -1000, 10000, true, nullptr},
    // CSS line-height <number>, never below 0 (css-inline-3).
    {"line_spacing", "text", 0, 1e4, true, nullptr},
    // CSS font-style oblique angle (css-fonts-4).
    {"italic", "text", -90, 90, true, nullptr},
    // gradient_angle: degrees clockwise, 0 = top to bottom.
    // gradient_scale: length as share of reach.
    {"gradient", "text shape", 0, 0, false, "linear radial"},
    {"gradient_angle", "text shape", -1e6, 1e6, true, nullptr},
    {"gradient_scale", "text shape", 0.01, 100, true, nullptr},
    {"gradient_spread", "text shape", 0, 0, false, "pad reflect repeat"},
    // CSS Color 4 color-interpolation-method (canvas_renderables.h, ramp_of).
    {"gradient_blend", "text shape stage environment", 0, 0, false,
     "rgb oklab hue steps"},
    {"cap", doc_sheet_kinds, 0, 0, false, "butt round square"},
    {"join", doc_sheet_kinds, 0, 0, false, "miter round bevel"},
    {"stroke_align", doc_sheet_kinds, 0, 0, false, "center inside outside"},
    {"bevel", doc_sheet_kinds, 0, 0, false,
     "none angular convex concave ogee step"},
    {"bevel_depth", doc_sheet_kinds, 0, 4096, true, nullptr},
    // Separate materials for a thick layer's other faces. Unset = same as
    // front.
    {"bevel_color", doc_sheet_kinds, 0, 0, false, ""},
    {"bevel_metallic", doc_sheet_kinds, 0, 1, true, nullptr},
    {"bevel_roughness", doc_sheet_kinds, 0, 1, true, nullptr},
    {"side_color", doc_sheet_kinds, 0, 0, false, ""},
    {"side_metallic", doc_sheet_kinds, 0, 1, true, nullptr},
    {"side_roughness", doc_sheet_kinds, 0, 1, true, nullptr},
    {"back_color", doc_sheet_kinds, 0, 0, false, ""},
    {"back_metallic", doc_sheet_kinds, 0, 1, true, nullptr},
    {"back_roughness", doc_sheet_kinds, 0, 1, true, nullptr},
    {"heads", "shape", 0, 0, false, "none end start both"},
    // Head size as a multiple of edge length.
    {"head_size", "shape", 0.5, 40, true, nullptr},
    {"head_shape", "shape", 0, 0, false,
     "arrow circle box chevron bar t_line square square_filled diamond "
     "diamond_filled arrow_hollow arrow_filled circle_hollow circle_filled "
     "teardrop_hollow teardrop_filled"},
    {"head_start", "shape", 0, 0, false,
     "arrow circle box chevron bar t_line square square_filled diamond "
     "diamond_filled arrow_hollow arrow_filled circle_hollow circle_filled "
     "teardrop_hollow teardrop_filled"},
    {"dash", doc_sheet_kinds, 0, 1000, true, nullptr},
    {"dash_gap", doc_sheet_kinds, 0, 1000, true, nullptr},
    {"dash_offset", doc_sheet_kinds, -1e4, 1e4, true, nullptr},
    // Filament PBR surface.
    {"metallic", doc_visible_kinds, 0, 1, true, nullptr},
    {"roughness", doc_visible_kinds, 0, 1, true, nullptr},
    {"reflectance", doc_visible_kinds, 0, 1, true, nullptr},
    // Glass (render code's own): ior bends light, dispersion parts colors,
    // swim distorts what is behind, dark absorbs over distance, vivid
    // saturates.
    {"ior", doc_visible_kinds, 1, 3, true, nullptr},
    {"dispersion", doc_visible_kinds, 0, 0.5, true, nullptr},
    {"swim", doc_visible_kinds, 0, 1, true, nullptr},
    {"dark", doc_visible_kinds, 0, 20, true, nullptr},
    {"vivid", doc_visible_kinds, 0, 3, true, nullptr},
    {"clear_coat", doc_visible_kinds, 0, 1, true, nullptr},
    {"clear_coat_roughness", doc_visible_kinds, 0, 1, true, nullptr},
    {"emissive", doc_visible_kinds, 0, 20, true, nullptr},
    {"sheen", doc_visible_kinds, 0, 1, true, nullptr},
    // Filament shading models. thick_glass/lacquer/bubble are custom .mat
    // files.
    {"shading", doc_visible_kinds, 0, 0, false,
     "lit cloth subsurface glass filament_glass lacquer bubble shadow_catcher "
     "holdout"},
    {"thickness", doc_visible_kinds, 0, 1, true, nullptr},
    // Negative = opposite direction.
    {"anisotropy", doc_visible_kinds, -1, 1, true, nullptr},
    // orthographic: no depth perspective. shift_x/y: lens shift (share of
    // image)
    // keeps uprights upright.
    {"projection", "camera", 0, 0, false, "perspective orthographic"},
    {"shift_x", "camera", -2, 2, true, nullptr},
    {"shift_y", "camera", -2, 2, true, nullptr},
    // Stage (layer 0) values. render_* describe export settings.
    // Color grading, bloom, vignette etc. are Filament viewer settings on the
    // shelf (stage/effects/viewer_settings.h).
    {"render_height", "stage", 0, 8640, false, nullptr},
    {"render_rate", "stage", 0, 240, false, nullptr, true},
    {"render_mbps", "stage", 0, 500, false, nullptr},
    {"render_blur", "stage", 0, 64, false, nullptr},
    {"render_alpha", "stage", 0, 1, false, nullptr},
    {"room", "stage environment video image text solid shape", 0, 0, false,
     "small_studio studio_small_02_2k lightroom venetian_crossroads_2k "
     "graffiti_shelter_2k parking_garage_2k pillars_2k"},
    {"tone_mapping", "stage environment video image text solid shape", 0, 0,
     false, "pbr_neutral agx agx_punchy aces linear"},
    {"hdr_file", "stage environment video image text solid shape", 0, 0, false,
     ""},
    {"environment", "stage environment video image text solid shape", 0, 10,
     true, nullptr},
    {"environment_rotate", "stage environment video image text solid shape",
     -1e6, 1e6, true, nullptr},
    // Per-layer lighting isolation (0 = own IBL only, 1 = inherit scene lights)
    // and offscreen 3D depth compositing mode (z_merge = depth-intersect stage).
    {"use_scene_lights", doc_visible_kinds, 0, 1, true, nullptr},
    {"depth_composite", doc_visible_kinds, 0, 0, false, "z_merge layer"},
    {"behind", "stage environment", 0, 0, false, "colour image hdr"},
    {"background", "stage environment", 0, 0, false, ""},
    {"background_gradient", "stage environment", 0, 0, false, "linear radial"},
    {"background_angle", "stage environment", -1e6, 1e6, true, nullptr},
    // Per-effect compositing & masking controls (prefixed by 6-hex instance ID).
    {"effect_mask", doc_visible_kinds, 0, 0, false,
     "auto none self below layer field"},
    {"effect_mask_layer", doc_visible_kinds, 0, 1e9, false, nullptr},
    {"effect_mask_field", doc_visible_kinds, 0, 0, false, ""},
    {"effect_mask_mode", doc_visible_kinds, 0, 0, false,
     "smooth solid quantum ising cell"},
    {"effect_mask_apply", doc_visible_kinds, 0, 0, false, "mask lift"},
    {"effect_mask_invert", doc_visible_kinds, 0, 1, false, nullptr},
    {"effect_output", doc_visible_kinds, 0, 0, false,
     "effect luma_mask alpha_mask key_black"},
    {"effect_output_invert", doc_visible_kinds, 0, 1, false, nullptr},
    {"effect_background", doc_visible_kinds, 0, 0, false, ""},
    {"effect_background_opacity", doc_visible_kinds, 0, 1, true, nullptr},
    {"effect_blend", doc_visible_kinds, 0, 0, false,
     "normal add screen multiply overlay"},
    {"effect_opacity", doc_visible_kinds, 0, 1, true, nullptr},
    // Shared Field Deposit bus & semantics (display / linear / data).
    {"deposit_field", doc_visible_kinds, 0, 0, false, ""},
    {"deposit_mode", doc_visible_kinds, 0, 0, false, "add max replace alpha"},
    {"deposit_semantics", doc_visible_kinds, 0, 0, false, "display linear data"},
    {"deposit_hide", doc_visible_kinds, 0, 1, false, nullptr},
    // Temporal Field (History / Feedback / Slit-Scan / Host Datamosh).
    {"temporal_mode", doc_visible_kinds, 0, 0, false,
     "none feedback slitscan datamosh"},
    {"temporal_amount", doc_visible_kinds, 0, 1, true, nullptr},
    {"temporal_field", doc_visible_kinds, 0, 1e9, false, nullptr},
    {"temporal_seek", doc_visible_kinds, 0, 0, false, "reset keep"},
    {"background_media", "stage environment", 0, 0, false, ""}};

}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_KINDS_H_
