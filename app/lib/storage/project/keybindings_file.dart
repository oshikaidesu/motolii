// The user's keybindings file, ~/.motolii/keybindings.json. Panels import this instead of dart:io.
import 'dart:io';

import 'package:motolii/storage/io/host_platform.dart' show userHomeFolder;

/// The text of ~/.motolii/keybindings.json. Throws when there is no such file.
String readKeybindingsText() =>
    File('$userHomeFolder/.motolii/keybindings.json').readAsStringSync();
