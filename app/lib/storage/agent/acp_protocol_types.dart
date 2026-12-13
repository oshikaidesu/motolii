// Pure-Dart ACP schema view models matching official `agent-client-protocol-schema` 1.25.0 JSON.
// Protocol wire handling lives in the official Rust SDK host (`app/acp_host/`).

/// Launch configuration for an ACP agent subprocess managed by `motolii_acp_host`.
class AcpAgentConfig {
  const AcpAgentConfig({
    required this.command,
    this.args = const [],
    this.env = const {},
    this.workingDirectory,
  });

  final String command;
  final List<String> args;
  final Map<String, String> env;
  final String? workingDirectory;
}

/// Standard JSON-RPC / ACP error codes returned by the official SDK host.
enum AcpErrorCode {
  authRequired(-32000),
  invalidRequest(-32600),
  methodNotFound(-32601),
  invalidParams(-32602),
  internalError(-32603);

  const AcpErrorCode(this.code);
  final int code;
}

/// JSON-RPC error returned from an ACP agent through `motolii_acp_host`.
class AcpRpcError implements Exception {
  const AcpRpcError({
    required this.code,
    required this.message,
    this.data,
    this.stderrTail = '',
  });

  final int code;
  final String message;
  final Object? data;
  final String stderrTail;

  @override
  String toString() => 'AcpRpcError($code): $message';
}

/// ACP prompt/message content block.
sealed class ContentBlock {
  const ContentBlock();
  Map<String, Object?> toJson();

  static ContentBlock? fromJson(Object? raw) {
    if (raw is! Map) return null;
    return switch (raw['type']) {
      'text' => TextContentBlock(text: '${raw['text'] ?? ''}'),
      'image' => ImageContent(
        data: '${raw['data'] ?? ''}',
        mimeType: '${raw['mimeType'] ?? 'image/png'}',
        uri: raw['uri'] as String?,
      ),
      'resource_link' => ResourceLink(
        name: '${raw['name'] ?? ''}',
        uri: '${raw['uri'] ?? ''}',
        title: raw['title'] as String?,
      ),
      _ => null,
    };
  }
}

class TextContentBlock extends ContentBlock {
  const TextContentBlock({required this.text});
  final String text;

  @override
  Map<String, Object?> toJson() => {'type': 'text', 'text': text};
}

class ImageContent extends ContentBlock {
  const ImageContent({required this.data, required this.mimeType, this.uri});
  final String data;
  final String mimeType;
  final String? uri;

  @override
  Map<String, Object?> toJson() => {
    'type': 'image',
    'data': data,
    'mimeType': mimeType,
    if (uri != null) 'uri': uri,
  };
}

class ResourceLink extends ContentBlock {
  const ResourceLink({required this.name, required this.uri, this.title});
  final String name;
  final String uri;
  final String? title;

  @override
  Map<String, Object?> toJson() => {
    'type': 'resource_link',
    'name': name,
    'uri': uri,
    if (title != null) 'title': title,
  };
}

class HttpHeader {
  const HttpHeader({required this.name, required this.value});
  final String name;
  final String value;

  Map<String, Object?> toJson() => {'name': name, 'value': value};
}

sealed class McpServer {
  const McpServer({required this.name});
  final String name;
  Map<String, Object?> toJson();
}

class McpServerHttp extends McpServer {
  const McpServerHttp({
    required super.name,
    required this.url,
    this.headers = const [],
  });
  final String url;
  final List<HttpHeader> headers;

  @override
  Map<String, Object?> toJson() => {
    'type': 'http',
    'name': name,
    'url': url,
    'headers': [for (final h in headers) h.toJson()],
  };
}

enum SessionConfigOptionCategory {
  mode,
  model,
  thoughtLevel,
  other;

  static SessionConfigOptionCategory? parse(Object? raw) => switch (raw) {
    'mode' => SessionConfigOptionCategory.mode,
    'model' => SessionConfigOptionCategory.model,
    'thought_level' ||
    'thoughtLevel' => SessionConfigOptionCategory.thoughtLevel,
    String s when s.isNotEmpty => SessionConfigOptionCategory.other,
    _ => null,
  };
}

class SessionConfigSelectOption {
  const SessionConfigSelectOption({
    required this.value,
    required this.name,
    this.description,
  });

  final String value;
  final String name;
  final String? description;

  static SessionConfigSelectOption? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final value = '${raw['value'] ?? ''}';
    if (value.isEmpty) return null;
    return SessionConfigSelectOption(
      value: value,
      name: '${raw['name'] ?? value}',
      description: raw['description'] as String?,
    );
  }
}

class SessionConfigSelectGroup {
  const SessionConfigSelectGroup({
    required this.group,
    required this.name,
    required this.options,
  });

  final String group;
  final String name;
  final List<SessionConfigSelectOption> options;
}

sealed class SessionConfigSelectOptions {
  const SessionConfigSelectOptions();

  static SessionConfigSelectOptions fromJson(Object? raw) {
    if (raw is! List || raw.isEmpty) {
      return const SessionConfigUngroupedOptions([]);
    }
    final first = raw.first;
    if (first is Map && first['options'] is List) {
      return SessionConfigGroupedOptions([
        for (final g in raw)
          if (g is Map)
            SessionConfigSelectGroup(
              group: '${g['group'] ?? g['name'] ?? ''}',
              name: '${g['name'] ?? g['group'] ?? ''}',
              options: [
                for (final o in (g['options'] as List?) ?? const [])
                  ?SessionConfigSelectOption.fromJson(o),
              ],
            ),
      ]);
    }
    return SessionConfigUngroupedOptions([
      for (final o in raw) ?SessionConfigSelectOption.fromJson(o),
    ]);
  }
}

class SessionConfigUngroupedOptions extends SessionConfigSelectOptions {
  const SessionConfigUngroupedOptions(this.options);
  final List<SessionConfigSelectOption> options;
}

class SessionConfigGroupedOptions extends SessionConfigSelectOptions {
  const SessionConfigGroupedOptions(this.groups);
  final List<SessionConfigSelectGroup> groups;
}

sealed class SessionConfigOption {
  const SessionConfigOption({
    required this.id,
    required this.name,
    this.description,
    this.category,
  });

  final String id;
  final String name;
  final String? description;
  final SessionConfigOptionCategory? category;

  static List<SessionConfigOption> parseList(Object? raw) {
    if (raw is! List) return const [];
    return [for (final item in raw) ?fromJson(item)];
  }

  static SessionConfigOption? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = '${raw['id'] ?? ''}';
    if (id.isEmpty) return null;
    final name = '${raw['name'] ?? id}';
    final desc = raw['description'] as String?;
    final cat = SessionConfigOptionCategory.parse(raw['category']);
    if (raw['type'] == 'boolean' || raw['currentValue'] is bool) {
      return SessionConfigBooleanOption(
        id: id,
        name: name,
        description: desc,
        category: cat,
        currentValue: raw['currentValue'] == true,
      );
    }
    return SessionConfigSelectOptionValue(
      id: id,
      name: name,
      description: desc,
      category: cat,
      currentValue: '${raw['currentValue'] ?? ''}',
      options: SessionConfigSelectOptions.fromJson(raw['options']),
    );
  }
}

class SessionConfigSelectOptionValue extends SessionConfigOption {
  const SessionConfigSelectOptionValue({
    required super.id,
    required super.name,
    super.description,
    super.category,
    required this.currentValue,
    required this.options,
  });

  final String currentValue;
  final SessionConfigSelectOptions options;
}

class SessionConfigBooleanOption extends SessionConfigOption {
  const SessionConfigBooleanOption({
    required super.id,
    required super.name,
    super.description,
    super.category,
    required this.currentValue,
  });

  final bool currentValue;
}

class SessionMode {
  const SessionMode({required this.id, required this.name, this.description});
  final String id;
  final String name;
  final String? description;
}

class SessionModeState {
  const SessionModeState({
    required this.currentModeId,
    required this.availableModes,
    this.meta,
  });

  final String currentModeId;
  final List<SessionMode> availableModes;
  final Map<String, Object?>? meta;

  static SessionModeState? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final cur = '${raw['currentModeId'] ?? ''}';
    final modes = <SessionMode>[
      for (final m in (raw['availableModes'] as List?) ?? const [])
        if (m is Map && '${m['id'] ?? ''}'.isNotEmpty)
          SessionMode(
            id: '${m['id']}',
            name: '${m['name'] ?? m['id']}',
            description: m['description'] as String?,
          ),
    ];
    if (cur.isEmpty && modes.isEmpty) return null;
    final rawMeta = raw['_meta'];
    return SessionModeState(
      currentModeId: cur,
      availableModes: modes,
      meta: rawMeta is Map ? Map<String, Object?>.from(rawMeta) : null,
    );
  }
}

enum PlanEntryStatus {
  pending,
  inProgress,
  completed;

  static PlanEntryStatus parse(Object? raw) => switch (raw) {
    'completed' => PlanEntryStatus.completed,
    'in_progress' || 'inProgress' => PlanEntryStatus.inProgress,
    _ => PlanEntryStatus.pending,
  };
}

class PlanEntry {
  const PlanEntry({required this.content, required this.status});
  final String content;
  final PlanEntryStatus status;

  static List<PlanEntry> parseList(Object? raw) {
    if (raw is! List) return const [];
    return [
      for (final item in raw)
        if (item is Map)
          PlanEntry(
            content: '${item['content'] ?? ''}',
            status: PlanEntryStatus.parse(item['status']),
          ),
    ];
  }
}

class AvailableCommand {
  const AvailableCommand({required this.name, required this.description});
  final String name;
  final String description;

  static List<AvailableCommand> parseList(Object? raw) {
    if (raw is! List) return const [];
    return [
      for (final item in raw)
        if (item is Map && '${item['name'] ?? ''}'.isNotEmpty)
          AvailableCommand(
            name: '${item['name']}',
            description: '${item['description'] ?? ''}',
          ),
    ];
  }
}

enum ToolKind {
  read,
  edit,
  delete,
  move,
  search,
  execute,
  think,
  fetch,
  switchMode,
  other;

  static ToolKind? parse(Object? raw) => switch (raw) {
    'read' => ToolKind.read,
    'edit' => ToolKind.edit,
    'delete' => ToolKind.delete,
    'move' => ToolKind.move,
    'search' => ToolKind.search,
    'execute' => ToolKind.execute,
    'think' => ToolKind.think,
    'fetch' => ToolKind.fetch,
    'switch_mode' || 'switchMode' => ToolKind.switchMode,
    'other' => ToolKind.other,
    _ => null,
  };
}

enum PermissionOptionKind {
  allowOnce,
  allowAlways,
  rejectOnce,
  rejectAlways,
  unknown;

  static PermissionOptionKind parse(Object? raw) => switch (raw) {
    'allow_once' || 'allowOnce' => PermissionOptionKind.allowOnce,
    'allow_always' || 'allowAlways' => PermissionOptionKind.allowAlways,
    'reject_once' || 'rejectOnce' => PermissionOptionKind.rejectOnce,
    'reject_always' || 'rejectAlways' => PermissionOptionKind.rejectAlways,
    _ => PermissionOptionKind.unknown,
  };
}

class PermissionOption {
  const PermissionOption({
    required this.optionId,
    required this.name,
    required this.kind,
  });

  final String optionId;
  final String name;
  final PermissionOptionKind kind;

  static PermissionOption? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = '${raw['optionId'] ?? ''}';
    if (id.isEmpty) return null;
    return PermissionOption(
      optionId: id,
      name: '${raw['name'] ?? id}',
      kind: PermissionOptionKind.parse(raw['kind']),
    );
  }
}

class ToolCallLocation {
  const ToolCallLocation({required this.path, this.line});
  final String path;
  final int? line;
}

class ToolCallUpdate {
  const ToolCallUpdate({
    required this.toolCallId,
    this.title,
    this.kind,
    this.locations,
  });

  final String toolCallId;
  final String? title;
  final ToolKind? kind;
  final List<ToolCallLocation>? locations;

  static ToolCallUpdate fromJson(Object? raw) {
    final map = raw is Map ? raw : const {};
    final rawLocs = map['locations'];
    final locs = rawLocs is List
        ? [
            for (final l in rawLocs)
              if (l is Map && '${l['path'] ?? ''}'.isNotEmpty)
                ToolCallLocation(
                  path: '${l['path']}',
                  line: l['line'] is int ? l['line'] as int : null,
                ),
          ]
        : null;
    return ToolCallUpdate(
      toolCallId: '${map['toolCallId'] ?? ''}',
      title: map['title'] as String?,
      kind: ToolKind.parse(map['kind']),
      locations: locs,
    );
  }
}

class RequestPermissionRequest {
  const RequestPermissionRequest({
    required this.sessionId,
    required this.toolCall,
    required this.options,
  });

  final String sessionId;
  final ToolCallUpdate toolCall;
  final List<PermissionOption> options;

  static RequestPermissionRequest fromJson(Map<String, Object?> json) =>
      RequestPermissionRequest(
        sessionId: '${json['sessionId'] ?? ''}',
        toolCall: ToolCallUpdate.fromJson(json['toolCall']),
        options: [
          for (final o in (json['options'] as List?) ?? const [])
            ?PermissionOption.fromJson(o),
        ],
      );
}

sealed class RequestPermissionOutcome {
  const RequestPermissionOutcome();
  Map<String, Object?> toJson();
}

class PermissionSelected extends RequestPermissionOutcome {
  const PermissionSelected({required this.optionId});
  final String optionId;

  @override
  Map<String, Object?> toJson() => {
    'outcome': 'selected',
    'optionId': optionId,
  };
}

class PermissionCancelled extends RequestPermissionOutcome {
  const PermissionCancelled();

  @override
  Map<String, Object?> toJson() => {'outcome': 'cancelled'};
}

/// Encodes `session/request_permission` response per the official ACP schema (`{"outcome": ...}`).
Map<String, Object?> encodePermissionResponse(
  RequestPermissionOutcome outcome,
) => {'outcome': outcome.toJson()};
