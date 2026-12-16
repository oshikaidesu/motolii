// The tiles the Create shelf always has (layers, shapes, solids, lights, materials), and what each one makes.
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/painting/app_glyphs.dart';
import 'package:motolii/workspace/dock/create/create_tile.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';

/// The groups of tiles that are always on the shelf: Layers, Shapes and Expression.
final builtInGroups = <(String, List<CreateTile>)>[
  (
    'Layers',
    [
      CreateTile(
        'Text',
        AppGlyphs.text,
        WindowTokens.toneText,
        'T',
        'Type layer',
      ),
      // The default lens is the preview's 30 degrees on Filament's 24 mm film, as the Camera tool panel shows (depth.dart _filmMm).
      CreateTile(
        'Camera',
        AppGlyphs.camera,
        WindowTokens.toneCamera,
        '⇧C',
        '3D camera, 45 mm',
      ),
      CreateTile('Null', AppGlyphs.nullObj, Grey.g76, '⇧N', 'Invisible parent'),
      CreateTile(
        'Copy Background',
        AppGlyphs.adjustment,
        WindowTokens.toneGroup,
        '',
        'Samples everything below — add effects to grade or distort the composite',
      ),
    ],
  ),
  (
    'Shapes',
    [
      // Square, polygon and star are one shape now: Sides turns it into a
      // polygon, Inner into a star, Roundness rounds the corners (Paths card).
      CreateTile(
        'Rectangle',
        AppGlyphs.rect,
        WindowTokens.toneShape,
        'R',
        'Sides · Inner · Roundness',
      ),
      CreateTile(
        'Ellipse',
        AppGlyphs.ellipse,
        WindowTokens.toneShape,
        'E',
        'Circle with ⇧',
      ),
      CreateTile(
        'Line',
        AppGlyphs.line,
        WindowTokens.toneShape,
        'L',
        'Open path',
      ),
      CreateTile(
        'Polygon',
        AppGlyphs.polygon,
        WindowTokens.toneShape,
        '',
        'Regular polygon (Points sets sides)',
      ),
      CreateTile(
        'Star',
        AppGlyphs.polygon,
        WindowTokens.toneShape,
        '',
        'Star shape (Points · Inner)',
      ),
      CreateTile(
        'Donut',
        AppGlyphs.radial,
        WindowTokens.toneShape,
        '',
        'Ring / donut path (Inner sets hole)',
      ),
      CreateTile(
        'Arc',
        AppGlyphs.radial,
        WindowTokens.toneShape,
        '',
        'Open or closed circular arc',
      ),
      CreateTile(
        'Arrow',
        AppGlyphs.line,
        WindowTokens.toneShape,
        '',
        'Arrow primitive',
      ),
      CreateTile(
        'Squircle',
        AppGlyphs.rect,
        WindowTokens.toneShape,
        '',
        'Superellipse (Points sets exponent 0.1..40)',
      ),
      CreateTile(
        'Cog',
        AppGlyphs.radial,
        WindowTokens.toneShape,
        '',
        'Gear / cog wheel',
      ),
      CreateTile(
        'Spiral',
        AppGlyphs.radial,
        WindowTokens.toneShape,
        '',
        'Archimedean spiral',
      ),
      CreateTile(
        'Chamfer',
        AppGlyphs.rect,
        WindowTokens.toneShape,
        '',
        'Beveled-corner rectangle',
      ),
      CreateTile(
        'Wave',
        AppGlyphs.line,
        WindowTokens.toneShape,
        '',
        'Procedural sine wave path',
      ),
    ],
  ),
  (
    // Every JS file that goes on a layer and moves its values comes after Empty (expressions.dart expressionsOf).
    'Expression',
    [
      CreateTile(
        'Empty',
        AppGlyphs.plus,
        InspectorSkin.tonePlace,
        '',
        'An empty expression on the picked thing (nothing picked: on a new board): write or paste each() into its card\'s code',
      ),
    ],
  ),
];

/// The engine's own 3D shapes. A tile is created by its kind, then its file or shape (see [layerOfTile]).
final solidGroup = (
  '3D',
  [
    CreateTile(
      'Ring',
      AppGlyphs.radial,
      WindowTokens.toneShape,
      '',
      'A solid ring',
    ),
    CreateTile(
      'Gem',
      AppGlyphs.polygon,
      WindowTokens.toneShape,
      '',
      'A cut solid',
    ),
    CreateTile(
      'Cube',
      AppGlyphs.rect,
      WindowTokens.toneShape,
      '',
      'A round-edged cube',
    ),
    CreateTile(
      'Floor',
      AppGlyphs.rect,
      WindowTokens.toneShape,
      '',
      'A wide flat floor that takes shadows',
    ),
    CreateTile('Ball', AppGlyphs.ellipse, WindowTokens.toneShape, '', 'A ball'),
  ],
);

/// Filament's own lights. They are layers of the project: placed and rotated like any other layer, and they light the solid layers.
final lightGroup = (
  'Light',
  [
    CreateTile(
      'Sun',
      AppGlyphs.light,
      WindowTokens.toneCamera,
      '',
      'Light from one way, everywhere',
    ),
    CreateTile(
      'Point',
      AppGlyphs.light,
      WindowTokens.toneCamera,
      '',
      'Light from a point, all round',
    ),
    CreateTile(
      'Spot',
      AppGlyphs.light,
      WindowTokens.toneCamera,
      '',
      'A cone of light',
    ),
    CreateTile(
      'Environment',
      AppGlyphs.radial,
      WindowTokens.toneText,
      '',
      'HDR room lighting, skybox & background on the timeline — trim, keyframe intensity/rotation, or stack multiple rooms',
    ),
  ],
);

/// Materials: Filament's own and the engine's, under the names a user knows (the engine's word is the shading value, see doc.h doc_material).
/// A material goes on the picked layer in place of the one it has, one at a time. Any visible layer can wear one: a flat layer
/// wears it on its own plane, and an image layer takes its color. With nothing picked, a ball wearing the material is created.
/// Materials are in Create, not among the colors. Each tile shows a ball wearing the material (material_tiles.dart).
final materialGroup = (
  'Material',
  [
    CreateTile(
      'Unlit',
      AppGlyphs.ellipse,
      WindowTokens.toneShape,
      '',
      'Flat unlit colour unaffected by scene lights',
    ),
    CreateTile(
      'Lit',
      AppGlyphs.ellipse,
      WindowTokens.toneShape,
      '',
      'Filament\'s lit surface: its colour, metal, rough, a clear coat',
    ),
    CreateTile(
      'Cloth',
      AppGlyphs.ellipse,
      WindowTokens.toneShape,
      '',
      'Soft, no sharp highlight, a sheen at its rim',
    ),
    CreateTile(
      'Subsurface',
      AppGlyphs.ellipse,
      WindowTokens.toneShape,
      '',
      'Light goes into it and comes out, as in wax or skin',
    ),
    CreateTile(
      'Glass',
      AppGlyphs.radial,
      WindowTokens.toneShape,
      '',
      'Thick glass: bends and tints what lies behind it',
    ),
    CreateTile(
      'Thin Glass',
      AppGlyphs.radial,
      WindowTokens.toneShape,
      '',
      'Filament\'s own glass: bends the room around it, a thin film\'s rainbow',
    ),
    CreateTile(
      'Lacquer',
      AppGlyphs.ellipse,
      WindowTokens.toneShape,
      '',
      'Its colour under a hard clear coat',
    ),
    CreateTile(
      'Bubble',
      AppGlyphs.radial,
      WindowTokens.toneShape,
      '',
      'Nearly clear, a bright rim',
    ),
    CreateTile(
      'Shadow Catcher',
      AppGlyphs.ellipse,
      WindowTokens.toneShape,
      '',
      'Invisible surface that catches shadows from scene lights',
    ),
    CreateTile(
      'Holdout',
      AppGlyphs.ellipse,
      WindowTokens.toneShape,
      '',
      'Cuts a transparent hole through objects behind it',
    ),
  ],
);

/// Tile name to the shading value it sets.
const shadingOfTile = {
  'Unlit': 'unlit',
  'Lit': 'lit',
  'Cloth': 'cloth',
  'Subsurface': 'subsurface',
  'Glass': 'glass',
  'Thin Glass': 'filament_glass',
  'Lacquer': 'lacquer',
  'Bubble': 'bubble',
  'Shadow Catcher': 'shadow_catcher',
  'Holdout': 'holdout',
};

/// The layer kinds that are visible, and so can wear a material.
const kindsThatWear = {'video', 'image', 'text', 'shape', 'solid'};

/// Tile name to the (kind, shape) of the layer it creates.
final layerOfTile = {
  'Text': ('text', defaultTextFont),
  // A flat color as large as the preview; the engine builds it that size.
  'Solid': ('shape', 'solid'),
  'Rectangle': ('shape', 'rect'),
  'Ellipse': ('shape', 'circle'),
  'Line': ('shape', 'line'),
  'Polygon': ('shape', 'polygon'),
  'Star': ('shape', 'star'),
  'Donut': ('shape', 'ring'),
  'Arc': ('shape', 'arc'),
  'Arrow': ('shape', 'arrow'),
  'Squircle': ('shape', 'squircle'),
  'Cog': ('shape', 'cog'),
  'Spiral': ('shape', 'spiral'),
  'Chamfer': ('shape', 'chamfer'),
  'Wave': ('shape', 'wave'),
  // Invisible: other layers can be parented to it.
  'Null': ('shape', 'null'),
  // The nearest camera that is on is the one the preview looks through.
  'Camera': ('camera', 'camera'),
  'Ring': ('solid', 'ring'),
  'Gem': ('solid', 'gem'),
  'Cube': ('solid', 'cube'),
  'Floor': ('solid', 'cube'),
  'Ball': ('solid', 'ball'),
  'Sun': ('light', 'sun'),
  'Point': ('light', 'point'),
  'Spot': ('light', 'spot'),
  'Environment': ('environment', 'small_studio'),
};

/// Transform values set on a layer right after its tile creates it, in the same undo step.
/// Floor follows Cinema 4D's Floor object: a Cube laid flat under the preview, because a flat Rectangle is unlit and takes no shadow.
/// Sun shines from above and in front
/// With no rotation a Sun would shine along the floor and light nothing on it.
const startValuesOfTile = <String, Map<String, double>>{
  'Floor': {'scale_x': 12, 'scale_y': .01, 'scale_z': 12, 'y': -.48},
  'Sun': {'rotate_x': -60, 'rotate_y': 35},
};

/// Values set on the picked layer when the Repeater is first added to it (its parameters js_StepX and js_Size).
/// They lay the copies out in a row, side by side and a little smaller each time, as the tile did before it was an expression.
/// Keyed by the expression's name.
const firstValuesOfExpression = <String, Map<String, double>>{
  'Repeater': {'js_StepX': 1.3, 'js_Size': .92},
};
