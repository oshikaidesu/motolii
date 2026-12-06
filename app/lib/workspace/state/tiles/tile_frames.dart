// Tile animation frames: 32 frames at 24 fps (~1.33s), the still index among them,
// and the filenames stored beside the tile's still (JPEG loop frames, PNG full-size frames).

/// The index of the still among the pictures: well into the motion (~0.93s).
const tileStill = 20;

/// How wide a tile's pictures are read (matches the 192px shrunk thumbnails on disk
/// so decoding never wastes CPU/RAM upscaling). A picture drawn again under its own
/// name is evicted at this width, or Flutter's image cache shows the old one.
const tileReadWide = 192;

/// The times its pictures are drawn at (32 frames at 24 fps, ~1.33s).
final tileMoments = [for (var k = 0; k < 32; k++) 0.1 + k / 24];

/// Its moving pictures: home_0.jpg … home_31.jpg beside its still.
String tileFrame(String home, int k) =>
    '${home.substring(0, home.length - 4)}_$k.jpg';

/// Its pictures at full size, before they are shrunk.
String tileDrawnFrame(String home, int k) =>
    '${home.substring(0, home.length - 4)}_$k.png';
