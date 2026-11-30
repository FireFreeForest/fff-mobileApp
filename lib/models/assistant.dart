import '../core/utils/json_utils.dart';

class AssistantAgent {
  const AssistantAgent({
    required this.id,
    required this.name,
    this.description = '',
    this.modelName = '',
  });

  final String id;
  final String name;
  final String description;
  final String modelName;

  factory AssistantAgent.fromJson(
    Map<String, dynamic> json, {
    String fallbackId = 'fff-data-analyst',
  }) {
    final model = json['model'];
    var modelName = '';
    if (model is Map) {
      modelName =
          model['modelId']?.toString() ?? model['name']?.toString() ?? '';
    } else if (model != null) {
      modelName = model.toString();
    }

    return AssistantAgent(
      id: (json['id']?.toString().trim().isNotEmpty ?? false)
          ? json['id'].toString().trim()
          : fallbackId,
      name: (json['name']?.toString().trim().isNotEmpty ?? false)
          ? json['name'].toString().trim()
          : 'Asisten Analis Fire Free Forest',
      description: json['instructions']?.toString() ??
          json['description']?.toString() ??
          '',
      modelName: modelName,
    );
  }
}

class AssistantThread {
  const AssistantThread({
    required this.id,
    required this.title,
    this.createdAt,
    this.updatedAt,
  });

  final String id;
  final String title;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  String get displayTitle =>
      title.trim().isEmpty ? 'Percakapan baru' : title.trim();

  AssistantThread copyWith({
    String? id,
    String? title,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return AssistantThread(
      id: id ?? this.id,
      title: title ?? this.title,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  factory AssistantThread.fromJson(Map<String, dynamic> json) {
    final id = (json['id'] ?? json['threadId'] ?? '').toString().trim();
    final rawTitle = (json['title'] ?? '').toString().trim();
    return AssistantThread(
      id: id,
      title: rawTitle.isEmpty ? 'Percakapan' : rawTitle,
      createdAt: parseDateTime(json['createdAt'] ?? json['created_at']),
      updatedAt: parseDateTime(json['updatedAt'] ?? json['updated_at']),
    );
  }
}

enum AssistantToolStatus { running, done, error }

class AssistantToolStep {
  const AssistantToolStep({
    required this.toolName,
    this.status = AssistantToolStatus.running,
    this.callId,
    this.title,
  });

  final String toolName;
  final AssistantToolStatus status;
  final String? callId;
  final String? title;

  String get friendlyLabel {
    final customTitle = title?.trim() ?? '';
    if (customTitle.isNotEmpty) {
      return customTitle;
    }
    final lower = toolName.toLowerCase();
    if (lower.contains('device') && lower.contains('status')) {
      return 'Memeriksa status perangkat';
    }
    if (lower.contains('device') || lower.contains('node')) {
      return 'Memuat daftar & info node';
    }
    if (lower.contains('telemetry') ||
        lower.contains('sensor') ||
        lower.contains('aggregate')) {
      return 'Membaca data telemetri & tren';
    }
    if (lower.contains('event') || lower.contains('alert')) {
      return 'Memeriksa riwayat kejadian';
    }
    if (lower.contains('command') || lower.contains('pump')) {
      return 'Mengecek riwayat perintah';
    }
    if (lower.contains('summary') || lower.contains('overview')) {
      return 'Menyusun ringkasan wilayah';
    }
    return 'Memproses data ($toolName)';
  }

  AssistantToolStep copyWith({
    String? toolName,
    AssistantToolStatus? status,
    String? callId,
    String? title,
  }) {
    return AssistantToolStep(
      toolName: toolName ?? this.toolName,
      status: status ?? this.status,
      callId: callId ?? this.callId,
      title: title ?? this.title,
    );
  }
}

enum AssistantRole { user, assistant }

class AssistantMessage {
  const AssistantMessage({
    required this.id,
    required this.role,
    required this.content,
    this.createdAt,
    this.toolSteps = const [],
    this.isStreaming = false,
    this.isError = false,
  });

  final String id;
  final AssistantRole role;
  final String content;
  final DateTime? createdAt;
  final List<AssistantToolStep> toolSteps;
  final bool isStreaming;
  final bool isError;

  AssistantMessage copyWith({
    String? id,
    AssistantRole? role,
    String? content,
    DateTime? createdAt,
    List<AssistantToolStep>? toolSteps,
    bool? isStreaming,
    bool? isError,
  }) {
    return AssistantMessage(
      id: id ?? this.id,
      role: role ?? this.role,
      content: content ?? this.content,
      createdAt: createdAt ?? this.createdAt,
      toolSteps: toolSteps ?? this.toolSteps,
      isStreaming: isStreaming ?? this.isStreaming,
      isError: isError ?? this.isError,
    );
  }

  static AssistantMessage? tryFromApiJson(Map<String, dynamic> json) {
    final rawRole = (json['role'] ?? '').toString().trim().toLowerCase();
    if (rawRole != 'user' && rawRole != 'assistant') {
      return null;
    }

    final text = _extractMessageText(json);
    if (text.trim().isEmpty) {
      return null;
    }

    final toolSteps = _extractToolSteps(json);

    return AssistantMessage(
      id: (json['id'] ?? '${rawRole}_${json.hashCode}').toString(),
      role: rawRole == 'user' ? AssistantRole.user : AssistantRole.assistant,
      content: text,
      createdAt: parseDateTime(json['createdAt'] ?? json['created_at']),
      toolSteps: toolSteps,
    );
  }

  static String _extractMessageText(Map<String, dynamic> json) {
    final content = json['content'];
    if (content is String) {
      return content;
    }

    if (content is Map) {
      final contentMap = parseMap(content);
      final mapParts = contentMap['parts'];
      if (mapParts is List) {
        final joined = _joinPartsText(mapParts);
        if (joined.trim().isNotEmpty) return joined;
      }
      final nestedContent = contentMap['content'];
      if (nestedContent is String && nestedContent.isNotEmpty) {
        return nestedContent;
      }
      final nestedText = contentMap['text']?.toString();
      if (nestedText != null && nestedText.isNotEmpty) {
        return nestedText;
      }
    }

    if (content is List) {
      final joined = _joinPartsText(content);
      if (joined.trim().isNotEmpty) return joined;
    }

    final parts = json['parts'];
    if (parts is List) {
      final joined = _joinPartsText(parts);
      if (joined.trim().isNotEmpty) return joined;
    }

    final text = json['text']?.toString();
    return text ?? '';
  }

  static String _joinPartsText(List<dynamic> parts) {
    final segments = <String>[];
    for (final part in parts) {
      final buffer = StringBuffer();
      _appendPartText(part, buffer);
      final chunk = buffer.toString();
      if (chunk.trim().isNotEmpty) {
        segments.add(chunk);
      }
    }
    return segments.join('\n\n');
  }

  static List<AssistantToolStep> _extractToolSteps(Map<String, dynamic> json) {
    final rawParts = <dynamic>[];
    final content = json['content'];
    if (content is Map && content['parts'] is List) {
      rawParts.addAll(content['parts'] as List);
    } else if (content is List) {
      rawParts.addAll(content);
    } else if (json['parts'] is List) {
      rawParts.addAll(json['parts'] as List);
    }

    final steps = <AssistantToolStep>[];
    final seenIds = <String>{};
    for (final part in rawParts) {
      if (part is! Map) continue;
      final map = parseMap(part);
      final type = map['type']?.toString().toLowerCase() ?? '';
      if (type != 'tool-invocation' && type != 'tool_invocation') continue;
      final inv = map['toolInvocation'] is Map
          ? parseMap(map['toolInvocation'])
          : map;
      final toolName = (inv['toolName'] ?? inv['name'] ?? 'tool').toString();
      final callId = (inv['toolCallId'] ?? inv['callId'])?.toString();
      final title = (map['title'] ?? inv['title'])?.toString();
      final state = (inv['state'] ?? '').toString().toLowerCase();
      final isError = inv['isError'] == true || state == 'error';
      if (callId != null && callId.isNotEmpty && !seenIds.add(callId)) {
        continue;
      }
      steps.add(
        AssistantToolStep(
          toolName: toolName,
          callId: callId,
          title: title,
          status: isError
              ? AssistantToolStatus.error
              : AssistantToolStatus.done,
        ),
      );
    }
    return steps;
  }

  static void _appendPartText(dynamic part, StringBuffer buffer) {
    if (part is String) {
      buffer.write(part);
      return;
    }
    if (part is! Map) return;
    final map = parseMap(part);
    final type = map['type']?.toString().toLowerCase() ?? '';
    if (type.isEmpty || type == 'text' || type == 'text-delta') {
      final text = map['text']?.toString() ?? map['content']?.toString();
      if (text != null && text.isNotEmpty) {
        buffer.write(text);
      }
    }
  }
}

sealed class AssistantStreamEvent {
  const AssistantStreamEvent();
}

class AssistantTextDelta extends AssistantStreamEvent {
  const AssistantTextDelta(this.text);
  final String text;
}

class AssistantToolCallEvent extends AssistantStreamEvent {
  const AssistantToolCallEvent({
    required this.toolName,
    this.callId,
    this.title,
  });
  final String toolName;
  final String? callId;
  final String? title;
}

class AssistantToolResultEvent extends AssistantStreamEvent {
  const AssistantToolResultEvent({
    required this.toolName,
    this.callId,
    this.title,
    this.isError = false,
  });
  final String toolName;
  final String? callId;
  final String? title;
  final bool isError;
}

class AssistantFinishEvent extends AssistantStreamEvent {
  const AssistantFinishEvent();
}

class AssistantErrorEvent extends AssistantStreamEvent {
  const AssistantErrorEvent(this.message);
  final String message;
}
