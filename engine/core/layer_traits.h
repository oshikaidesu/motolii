#ifndef MOTOLII_CORE_LAYER_TRAITS_H_
#define MOTOLII_CORE_LAYER_TRAITS_H_
// Compile-time LayerKind enum, bitmask helpers, and capability table (SSOT).
// Replaces scattered string-comparison chains across match/, cards/, and entry/.

#include <array>
#include <cstdint>
#include <string_view>

namespace motolii::core {

enum class LayerKind : uint8_t {
  Unknown = 0,
  Video,
  Image,
  Text,
  Solid,
  Shape,
  Camera,
  Light,
  Environment,
  Stage,
  Count,
};

using LayerKindMask = uint16_t;

constexpr LayerKindMask kind_bit(LayerKind k) {
  return static_cast<LayerKindMask>(1u << static_cast<uint8_t>(k));
}

inline constexpr LayerKindMask kMaskVideo = kind_bit(LayerKind::Video);
inline constexpr LayerKindMask kMaskImage = kind_bit(LayerKind::Image);
inline constexpr LayerKindMask kMaskText = kind_bit(LayerKind::Text);
inline constexpr LayerKindMask kMaskSolid = kind_bit(LayerKind::Solid);
inline constexpr LayerKindMask kMaskShape = kind_bit(LayerKind::Shape);
inline constexpr LayerKindMask kMaskCamera = kind_bit(LayerKind::Camera);
inline constexpr LayerKindMask kMaskLight = kind_bit(LayerKind::Light);
inline constexpr LayerKindMask kMaskEnvironment =
    kind_bit(LayerKind::Environment);
inline constexpr LayerKindMask kMaskStage = kind_bit(LayerKind::Stage);

inline constexpr LayerKindMask kMaskVisible =
    kMaskVideo | kMaskImage | kMaskText | kMaskSolid | kMaskShape;
inline constexpr LayerKindMask kMaskPlaced =
    kMaskVisible | kMaskCamera | kMaskLight;
inline constexpr LayerKindMask kMaskSheet = kMaskText | kMaskShape | kMaskImage;
inline constexpr LayerKindMask kMaskSheetSolid = kMaskSheet | kMaskSolid;
inline constexpr LayerKindMask kMaskVideoSheet = kMaskVideo | kMaskSheet;
inline constexpr LayerKindMask kMaskAllLayers = kMaskPlaced | kMaskEnvironment;
inline constexpr LayerKindMask kMaskScripted =
    kMaskVisible | kMaskStage | kMaskCamera;
inline constexpr LayerKindMask kMaskScriptCard = kMaskScripted | kMaskLight;

struct LayerTraits {
  LayerKind kind = LayerKind::Unknown;
  const char* name = "";
  bool isVisual = false;
  bool isPlaced = false;
  bool hasSpace = false;
  bool hasBlend = false;
  bool canFill = false;
  bool canStroke = false;
  bool canFlatLook = false;
  bool canSolidFx = false;
  bool canAudio = false;
  bool canScriptParams = false;
  bool requiresFileIfNoShape = false;
  bool defaultSpace3D = false;
  constexpr const char* default_space_word() const {
    return defaultSpace3D ? "3d" : "2.5d";
  }
};

inline constexpr std::array<LayerTraits,
                            static_cast<size_t>(LayerKind::Count)>
    kLayerTraits = {{
        // Unknown
        {LayerKind::Unknown, "", false, false, false, false, false, false,
         false, false, false, false, false, false},
        // Video
        {LayerKind::Video, "video", true, true, true, true, false, false, true,
         false, true, true, true, false},
        // Image
        {LayerKind::Image, "image", true, true, true, true, false, false, true,
         false, false, true, true, false},
        // Text
        {LayerKind::Text, "text", true, true, true, true, true, true, true,
         false, false, true, true, false},
        // Solid
        {LayerKind::Solid, "solid", true, true, true, true, true, false, false,
         true, false, true, true, true},
        // Shape
        {LayerKind::Shape, "shape", true, true, true, true, true, true, true,
         false, false, true, true, false},
        // Camera
        {LayerKind::Camera, "camera", false, true, false, false, false, false,
         false, false, false, true, false, false},
        // Light
        {LayerKind::Light, "light", false, true, false, false, true, false,
         false, false, false, true, false, false},
        // Environment
        {LayerKind::Environment, "environment", false, false, false, false,
         false, false, false, false, false, true, false, false},
        // Stage
        {LayerKind::Stage, "stage", false, false, false, false, false, false,
         false, false, false, true, false, false},
    }};

constexpr LayerKind parse_layer_kind(std::string_view name) {
  for (size_t i = 1; i < kLayerTraits.size(); ++i) {
    if (name == kLayerTraits[i].name) return kLayerTraits[i].kind;
  }
  return LayerKind::Unknown;
}

constexpr const LayerTraits& layer_traits(LayerKind k) {
  const size_t idx = static_cast<size_t>(k);
  return idx < kLayerTraits.size() ? kLayerTraits[idx] : kLayerTraits[0];
}

constexpr const LayerTraits& layer_traits(std::string_view name) {
  return layer_traits(parse_layer_kind(name));
}

constexpr bool kind_in_mask(LayerKind k, LayerKindMask mask) {
  return (mask & kind_bit(k)) != 0;
}

constexpr bool kind_in_mask(std::string_view name, LayerKindMask mask) {
  return kind_in_mask(parse_layer_kind(name), mask);
}

constexpr bool is_audio_kind(std::string_view name) {
  return layer_traits(name).canAudio || name == "audio";
}

constexpr bool is_3d_space(std::string_view space) {
  return space == "3d" || space == "2.5d";
}

constexpr bool ascii_ieq(std::string_view a, std::string_view b) {
  if (a.size() != b.size()) return false;
  for (size_t i = 0; i < a.size(); ++i) {
    const unsigned char ca = static_cast<unsigned char>(a[i]);
    const unsigned char cb = static_cast<unsigned char>(b[i]);
    const unsigned char la = (ca >= 'A' && ca <= 'Z') ? ca + 32 : ca;
    const unsigned char lb = (cb >= 'A' && cb <= 'Z') ? cb + 32 : cb;
    if (la != lb) return false;
  }
  return true;
}

constexpr bool is_photo_extension(std::string_view ext) {
  return ascii_ieq(ext, ".jpg") || ascii_ieq(ext, ".jpeg") ||
         ascii_ieq(ext, ".png") || ascii_ieq(ext, ".webp") ||
         ascii_ieq(ext, ".bmp") || ascii_ieq(ext, ".avif") ||
         ascii_ieq(ext, ".tga") || ascii_ieq(ext, ".tif") ||
         ascii_ieq(ext, ".tiff") || ascii_ieq(ext, ".psd") ||
         ascii_ieq(ext, ".psb");
}

constexpr bool is_point_cloud_extension(std::string_view ext) {
  return ascii_ieq(ext, ".ply") || ascii_ieq(ext, ".splat") ||
         ascii_ieq(ext, ".sog");
}

// Resolves effective per-instance traits (null group shapes skip fill/stroke/
// flat-look; photo images enable stroke).
inline LayerTraits layer_traits_for(std::string_view kind,
                                    std::string_view shape = {},
                                    std::string_view fileExt = {}) {
  LayerTraits t = layer_traits(kind);
  if (t.kind == LayerKind::Shape && shape == "null") {
    t.canFill = false;
    t.canStroke = false;
    t.canFlatLook = false;
  } else if (t.kind == LayerKind::Image && is_photo_extension(fileExt)) {
    t.canStroke = true;
  }
  return t;
}

}  // namespace motolii::core

#endif  // MOTOLII_CORE_LAYER_TRAITS_H_
