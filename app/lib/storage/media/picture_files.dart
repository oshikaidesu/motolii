// Image providers from disk and CLIP picture feature cache.
// Panels import this instead of dart:io.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha1;
import 'package:flutter/painting.dart'
    show FileImage, ImageProvider, ResizeImage;

import 'package:motolii/storage/io/host_platform.dart' show userCacheFolder;
import 'package:motolii/storage/io/json_file.dart' show fileKeep;

/// The image in [path], shrunk to [cacheWidth] wide when given.
ImageProvider imageFile(String path, {int? cacheWidth}) {
  final image = FileImage(File(path));
  return cacheWidth == null ? image : ResizeImage(image, width: cacheWidth);
}

/// Path of the CLIP image encoder [name] (clip_b32 is OpenAI's ViT-B/32, fontclip_b32 is FontCLIP's) if it has been
/// built (engine/deps/likeness_models.py), otherwise null. Without a model the maps use tiny colours
/// (ImageFeatures.tiny).
String? likenessModel(String name) {
  final f = '$userCacheFolder/models/$name.onnx';
  return File(f).existsSync() ? f : null;
}

/// The cache file for an image's feature vector, in the per-user Motolii cache's `looks` folder.
/// [key] combines the model, the image and when it was drawn. [featuresKept] returns null when nothing is cached.
File _look(String key) =>
    File('$userCacheFolder/looks/${sha1.convert(utf8.encode(key))}.f32');

Float32List? featuresKept(String key) {
  try {
    final had = _look(key).readAsBytesSync();
    return had.isEmpty || had.length % 4 != 0
        ? null
        : had.buffer.asFloat32List(had.offsetInBytes, had.lengthInBytes ~/ 4);
  } catch (_) {
    return null;
  }
}

void keepFeatures(String key, Float32List v) {
  fileKeep(_look(key), Float32List.fromList(v).buffer.asUint8List());
}
