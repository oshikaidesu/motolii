// Where a shelf's map is kept between sessions: its positions as JSON, one file for each shelf.
import 'dart:io';

import 'package:motolii/storage/io/host_platform.dart' show userCacheFolder;
import 'package:motolii/storage/io/json_file.dart' show fileKeep;

/// Where the maps are cached between sessions. A test points it elsewhere with [shelfMapsAt], so the user's own
/// cache is left alone.
Directory _cacheFolder = Directory(userCacheFolder);

/// Sets where the maps are cached between sessions. A test points it at a folder of its own.
void shelfMapsAt(Directory d) => _cacheFolder = d;

Future<String> readMapCache(String name) =>
    File('${_cacheFolder.path}/map_$name.json').readAsString();

Future<void> writeMapCache(String name, String text) async =>
    fileKeep(File('${_cacheFolder.path}/map_$name.json'), text);
