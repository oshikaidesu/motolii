#ifndef MOTOLII_DOCUMENT_EVALUATE_MATERIAL_H_
#define MOTOLII_DOCUMENT_EVALUATE_MATERIAL_H_
// Contains the material a layer wears and the helpers that reach the materials
// and renderables of a layer on the stage.

#include <filament/RenderableManager.h>
#include <utils/Entity.h>

#include <functional>
#include <string>

#include "stage/render/render_stage.h"

namespace motolii {

struct Doc;
struct DocShownLayer;

// Returns the material a layer wears. In the Material group of the Create tab
// any layer can wear one, one at a time, and the shading property names it.
// Documents from before that group existed filled a solid with glass to get
// glass, so a solid filled with glass wears glass. Returns "" for none: a solid
// then uses Filament's lit surface, and a flat layer is drawn as it is.
std::string doc_material(Doc& d, int layer);
// Returns the variant of the material for a flat layer (a video, image, text or
// shape): the variant of flat.mat made for it (materials/build.sh), with the
// image as its colour. Returns "" for none, and the layer is then drawn as it
// is. For glass the stage behind the layer is read (doc_layers_read).
std::string doc_sheet_material(Doc& d, int layer);
// Returns the 1-based index in flat.mat's blendWay of a blend mode that reads
// the pixels underneath, as defined by the W3C compositing specification and
// implemented by After Effects and ThorVG. Returns 0 for the modes that the
// GPU's own blending does: normal, add, multiply and screen.
int doc_blend_way(const std::string& word);
// Extended shader blend index covering all 25 modes (0=normal, 1..21=W3C,
// 22=multiply, 23=screen, 24=add) for continuous blend-mode morphing.
int doc_blend_way_all(const std::string& word);
// Evaluates `blend` at `now` into blend_way.glsl's packed float (`kA | kB<<5 | uQ<<10`),
// enabling zero-rebuild continuous morphing between any two blend modes.
float doc_blend_way_sample(Doc& d, int layer, double now);
// Calls `each` with every material instance of a layer on the stage: the one of
// a sheet, the ones of a built-in shape (as many as it is drawn by), and every
// face of a 3D file.
void doc_material_instances(
    Stage& s, const DocShownLayer& t,
    const std::function<void(filament::MaterialInstance*)>& each);
// Calls `each` with each part of a layer that is drawn, as Filament
// renderables.
void doc_entities(Stage& s, const DocShownLayer& t,
                  const std::function<void(utils::Entity)>& each);
// Calls `each` with the renderable manager and the instance of each drawn part
// of a layer.
void doc_parts(
    Stage& s, const DocShownLayer& t,
    const std::function<void(filament::RenderableManager&,
                             filament::RenderableManager::Instance)>& each);
// Binds `tex` to `look`'s sampler `name` (wrap: 0=clamp, 1=repeat, 2=mirror).
void doc_bind_texture(filament::MaterialInstance* look, const char* name,
                      filament::Texture* tex, bool linear = false,
                      int wrapS = 0, int wrapT = -1);
// Sets an entity's local transform or reads its world transform.
void doc_set_entity_transform(Stage& s, utils::Entity e,
                              const filament::math::mat4f& place);
filament::math::mat4f doc_entity_world_transform(Stage& s, utils::Entity e);

}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_EVALUATE_MATERIAL_H_
