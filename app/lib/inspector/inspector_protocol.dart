// Typed key and routing protocol shared across Inspector UI, Workspace Feed Adapter, and Engine Write Service.

/// Builds and parses Inspector value keys (`v_<prop>`) and keyframe watcher keys (`key:<inspectorKey>`).
abstract final class InspectorKey {
  /// Prefix for every Inspector parameter/value key (`v_<engineProp>`).
  static const String valuePrefix = 'v_';

  /// Prefix for keyframe-mark watcher keys (`key:<inspectorKey>`).
  static const String keyedPrefix = 'key:';

  /// Prefix for macro slot property names (`macro_1` .. `macro_8`).
  static const String macroPrefix = 'macro_';

  /// Encodes an engine property name (e.g. `opacity`) as an Inspector key (`v_opacity`).
  static String value(String name) => '$valuePrefix$name';

  /// Encodes an Inspector key (e.g. `v_opacity` or `v_position`) as a keyframe watcher key (`key:v_opacity`).
  static String keyed(String inspectorKey) => '$keyedPrefix$inspectorKey';

  /// Encodes a raw engine property name directly as a keyframe watcher key (`key:v_<name>`).
  static String keyedValue(String name) => '$keyedPrefix$valuePrefix$name';

  /// Encodes a 2D sub-axis value key (e.g. `v_center.x`).
  static String subValue(String name, String axis) => '$valuePrefix$name.$axis';

  /// Encodes a macro channel value key (`v_macro_<slot>`).
  static String macro(int slot) => '$valuePrefix$macroPrefix$slot';

  /// True when [key] carries the Inspector value prefix (`v_`).
  static bool isValue(String key) => key.startsWith(valuePrefix);

  /// True when [key] carries the keyframe-watcher prefix (`key:`).
  static bool isKeyed(String key) => key.startsWith(keyedPrefix);

  /// Strips the `v_` prefix from [key], or returns null when [key] is not a value key.
  static String? stripValue(String key) =>
      isValue(key) ? key.substring(valuePrefix.length) : null;

  /// Strips the `key:` prefix from [key], or returns null when [key] is not a keyframe watcher key.
  static String? stripKeyed(String key) =>
      isKeyed(key) ? key.substring(keyedPrefix.length) : null;

  /// Returns the underlying engine property name after removing optional `key:` and `v_` prefixes.
  static String rawName(String key) {
    final unkeyed = stripKeyed(key) ?? key;
    return stripValue(unkeyed) ?? unkeyed;
  }
}

/// Reserved `InspectorValues.strings` keys for transient shelf-link routing (`LinkLine` / `ColorLink`).
abstract final class InspectorRoute {
  /// Target shelf route string (e.g. `Browser › Colors`), dispatched to `InspectorEdits.onRoute`.
  static const String pathKey = 'route';

  /// Aimed Inspector value key (`v_<prop>`), dispatched to `InspectorEdits.onAim`.
  static const String aimKey = 'route.at';

  /// True when [key] is a transient routing key that must not be synced to the document.
  static bool isRouteKey(String key) => key == pathKey || key == aimKey;
}
