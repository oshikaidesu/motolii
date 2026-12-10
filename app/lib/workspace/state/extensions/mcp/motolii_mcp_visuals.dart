// Vision PNG downscaling for MCP and ACP image attachments.
part of 'motolii_mcp_bridge.dart';

/// Downscales a full-res stage PNG to [maxWidth] before base64 encoding so
/// LLM Vision turns stay fast and token-lean while keeping details crisp.
Future<({String data, String mimeType})?> downscalePngForVision(
  String path, {
  int maxWidth = 640,
}) async {
  final raw = await readBytesOrNullAsync(path);
  if (raw == null) return null;
  ui.Codec? codec;
  ui.Image? img;
  try {
    codec = await ui.instantiateImageCodec(raw, targetWidth: maxWidth);
    final frame = await codec.getNextFrame();
    img = frame.image;
    final pngData = await img.toByteData(format: ui.ImageByteFormat.png);
    if (pngData == null) return readBase64Image(path);
    return (
      data: base64Encode(pngData.buffer.asUint8List()),
      mimeType: 'image/png',
    );
  } catch (_) {
    return readBase64Image(path);
  } finally {
    img?.dispose();
    codec?.dispose();
  }
}
