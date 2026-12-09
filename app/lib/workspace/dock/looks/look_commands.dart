// File-level helpers for user-saved Looks and Elements (ownership, rename, delete, thumbnail path).
import 'package:motolii/storage/io/disk.dart' show existsFile;
import 'package:motolii/storage/shelf/shelf_disk.dart'
    show deleteFile, moveFile;
import 'package:motolii/workspace/state/document/engine_access.dart'
    show ownFolder;

/// Optional override for [ownFolder] in tests so Look file mutations never touch the real home directory.
String? looksOwnFolderOverride;

String _ownRoot() =>
    (looksOwnFolderOverride ?? ownFolder()).replaceAll(r'\', '/');

/// Whether [file] belongs to the user's own looks/elements folder (built-in library items are read-only).
bool isUserLookFile(String file) {
  final norm = file.replaceAll(r'\', '/');
  final own = _ownRoot();
  if (own.isEmpty) return false;
  return norm.startsWith('$own/looks/') || norm.startsWith('$own/elements/');
}

/// Companion `.png` thumbnail path matching the engine's `doc_preset_names()` convention.
String lookThumbnailPath(String file) {
  final slash = file.lastIndexOf('/');
  final dot = file.lastIndexOf('.');
  return dot > slash ? '${file.substring(0, dot)}.png' : '$file.png';
}

/// Resolves the best preview image path for a Look: prefers engine-reported picture, then sibling `.png`.
String resolveLookPicture(String file, String reported) {
  if (reported.isNotEmpty) return reported;
  final png = lookThumbnailPath(file);
  return existsFile(png) ? png : '';
}

/// Renames a user-saved Look or Element file (and any companion `.png`).
/// Returns the new path and an empty error on success, or `(newFile: null, error: reason)` on failure.
({String? newFile, String error}) renameUserLook(
  String file,
  String to, {
  Iterable<String> taken = const [],
}) {
  if (!isUserLookFile(file)) {
    return (newFile: null, error: 'Only saved looks can be renamed');
  }
  final name = to.trim();
  if (name.isEmpty) {
    return (newFile: null, error: 'Give it a name');
  }
  if (name.startsWith('.') || RegExp(r'[/\\:~\t\n]').hasMatch(name)) {
    return (newFile: null, error: 'A name without / \\ : ~ or a leading dot');
  }
  if (taken.any((t) => t.toLowerCase() == name.toLowerCase())) {
    return (newFile: null, error: '"$name" already exists');
  }
  final norm = file.replaceAll(r'\', '/');
  final slash = norm.lastIndexOf('/');
  final dot = norm.lastIndexOf('.');
  final dir = slash >= 0 ? norm.substring(0, slash) : '';
  final ext = dot > slash ? norm.substring(dot) : '.motolii';
  final nextFile = dir.isEmpty ? '$name$ext' : '$dir/$name$ext';
  if (nextFile == norm) {
    return (newFile: nextFile, error: '');
  }
  if (existsFile(nextFile)) {
    return (newFile: null, error: '"$name" already exists');
  }
  try {
    if (existsFile(file)) {
      moveFile(file, nextFile);
    }
    final oldPng = lookThumbnailPath(file);
    if (existsFile(oldPng)) {
      final newPng = lookThumbnailPath(nextFile);
      if (!existsFile(newPng)) moveFile(oldPng, newPng);
    }
    return (newFile: nextFile, error: '');
  } catch (e) {
    return (newFile: null, error: '$e');
  }
}

/// Deletes a user-saved Look or Element file (and any companion `.png`).
/// Returns '' on success or an error reason if refused.
String deleteUserLook(String file) {
  if (!isUserLookFile(file)) {
    return 'Only saved looks can be deleted';
  }
  try {
    if (existsFile(file)) {
      deleteFile(file);
    }
    final png = lookThumbnailPath(file);
    if (existsFile(png)) {
      deleteFile(png);
    }
    return '';
  } catch (e) {
    return '$e';
  }
}
