import 'dart:async';
import 'dart:convert';

import 'package:uuid/uuid.dart';

import '../core/network/api_client.dart';
import '../core/network/api_exception.dart';
import '../core/storage/secure_token_store.dart';
import '../core/utils/json_utils.dart';
import '../models/assistant.dart';

class AssistantRepository {
  AssistantRepository({
    required this._apiClient,
    this._tokenStore,
  });

  static const String defaultAgentId = 'fff-data-analyst';
  static const String _mastraPrefix = '/api/v1/mastra/api';

  final ApiClient _apiClient;
  final SecureTokenStore? _tokenStore;
  final _uuid = const Uuid();

  String generateThreadId() {
    return 'thr_${_uuid.v4().replaceAll('-', '')}';
  }

  Future<AssistantAgent> getAgent({String agentId = defaultAgentId}) async {
    final decoded = await _apiClient.getAnyJson('$_mastraPrefix/agents/$agentId');
    if (decoded is Map) {
      return AssistantAgent.fromJson(parseMap(decoded), fallbackId: agentId);
    }
    return AssistantAgent(
      id: agentId,
      name: 'Asisten Analis Fire Free Forest',
    );
  }

  Future<List<AssistantThread>> listThreads({
    String agentId = defaultAgentId,
  }) async {
    final decoded = await _apiClient.getAnyJson(
      '$_mastraPrefix/memory/threads',
      query: {'agentId': agentId},
    );

    final rawList = _extractList(decoded, keys: const ['threads', 'data', 'items']);
    final threads = rawList
        .whereType<Map>()
        .map((item) => AssistantThread.fromJson(parseMap(item)))
        .where((thread) => thread.id.isNotEmpty)
        .toList();

    threads.sort((a, b) {
      final aTime = a.updatedAt ?? a.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      final bTime = b.updatedAt ?? b.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      return bTime.compareTo(aTime);
    });
    return threads;
  }

  Future<AssistantThread> createThread({
    String? threadId,
    String? title,
    String agentId = defaultAgentId,
  }) async {
    final normalizedId =
        (threadId != null && threadId.trim().isNotEmpty)
            ? threadId.trim()
            : generateThreadId();
    final resourceId = await _resolveResourceId();

    final response = await _apiClient.postJson(
      '$_mastraPrefix/memory/threads',
      query: {'agentId': agentId},
      body: {
        'threadId': normalizedId,
        if (resourceId != null && resourceId.isNotEmpty) 'resourceId': resourceId,
        if (title != null && title.trim().isNotEmpty) 'title': title.trim(),
      },
    );

    final threadMap = response['thread'] is Map
        ? parseMap(response['thread'])
        : (response['data'] is Map ? parseMap(response['data']) : response);

    final parsed = AssistantThread.fromJson(threadMap);
    if (parsed.id.isNotEmpty) {
      return parsed;
    }
    return AssistantThread(
      id: normalizedId,
      title: (title != null && title.trim().isNotEmpty)
          ? title.trim()
          : 'Percakapan baru',
      createdAt: DateTime.now().toUtc(),
      updatedAt: DateTime.now().toUtc(),
    );
  }

  Future<AssistantThread> renameThread(
    String threadId,
    String title, {
    String agentId = defaultAgentId,
  }) async {
    final response = await _apiClient.patchJson(
      '$_mastraPrefix/memory/threads/${Uri.encodeComponent(threadId)}',
      query: {'agentId': agentId},
      body: {'title': title.trim()},
    );
    final threadMap = response['thread'] is Map
        ? parseMap(response['thread'])
        : (response['data'] is Map ? parseMap(response['data']) : response);
    final parsed = AssistantThread.fromJson(threadMap);
    return parsed.id.isNotEmpty
        ? parsed
        : AssistantThread(id: threadId, title: title.trim());
  }

  Future<void> deleteThread(
    String threadId, {
    String agentId = defaultAgentId,
  }) async {
    await _apiClient.delete(
      '$_mastraPrefix/memory/threads/${Uri.encodeComponent(threadId)}',
      query: {'agentId': agentId},
    );
  }

  Future<List<AssistantMessage>> listMessages(
    String threadId, {
    String agentId = defaultAgentId,
  }) async {
    final decoded = await _apiClient.getAnyJson(
      '$_mastraPrefix/memory/threads/${Uri.encodeComponent(threadId)}/messages',
      query: {'agentId': agentId},
    );

    final rawList = _extractList(
      decoded,
      keys: const ['messages', 'uiMessages', 'data', 'items'],
    );
    final messages = <AssistantMessage>[];
    for (final item in rawList) {
      if (item is Map) {
        final msg = AssistantMessage.tryFromApiJson(parseMap(item));
        if (msg != null) {
          messages.add(msg);
        }
      }
    }
    return messages;
  }

  Future<String> generateReply({
    required String prompt,
    required String threadId,
    String agentId = defaultAgentId,
  }) async {
    final response = await _apiClient.postJson(
      '$_mastraPrefix/agents/$agentId/generate',
      timeout: const Duration(seconds: 90),
      body: {
        'messages': [
          {'role': 'user', 'content': prompt},
        ],
        'memory': {'thread': threadId},
      },
    );

    final text = _extractGeneratedText(response);
    if (text.trim().isEmpty) {
      throw const ApiException(
        'Asisten tidak mengembalikan jawaban.',
        code: 'empty_response',
      );
    }
    return text;
  }

  Stream<AssistantStreamEvent> streamReply({
    required String prompt,
    required String threadId,
    String agentId = defaultAgentId,
  }) async* {
    final response = await _apiClient.sendStream(
      'POST',
      '$_mastraPrefix/agents/$agentId/stream',
      body: {
        'messages': [
          {'role': 'user', 'content': prompt},
        ],
        'memory': {'thread': threadId},
      },
    );

    final contentType =
        response.headers['content-type']?.toLowerCase() ?? '';
    if (contentType.contains('application/json') &&
        !contentType.contains('event-stream')) {
      final rawBytes = await response.stream.toBytes();
      final body = utf8.decode(rawBytes, allowMalformed: true).trim();
      if (body.isNotEmpty) {
        try {
          final decoded = jsonDecode(body);
          if (decoded is Map) {
            final text = _extractGeneratedText(parseMap(decoded));
            if (text.isNotEmpty) {
              yield AssistantTextDelta(text);
            }
          }
        } on FormatException {
          throw const ApiException(
            'Format respons asisten tidak valid.',
            code: 'invalid_json',
          );
        }
      }
      yield const AssistantFinishEvent();
      return;
    }

    var buffer = '';
    var emittedAnyText = false;
    var sawFinish = false;
    await for (final chunk
        in response.stream
            .transform(const Utf8Decoder(allowMalformed: true))
            .timeout(const Duration(seconds: 75))) {
      buffer += chunk;

      // Support Mastra record-separator (\x1E) or standard newline-delimited SSE.
      while (true) {
        final rsIndex = buffer.indexOf('\x1E');
        final nlIndex = buffer.indexOf('\n');

        int cutIndex;
        if (rsIndex != -1 && (nlIndex == -1 || rsIndex < nlIndex)) {
          cutIndex = rsIndex;
        } else if (nlIndex != -1) {
          cutIndex = nlIndex;
        } else {
          break;
        }

        final segment = buffer.substring(0, cutIndex).replaceAll('\r', '').trim();
        buffer = buffer.substring(cutIndex + 1);

        if (segment.isEmpty) continue;
        for (final event in _parseStreamLine(segment)) {
          if (event is AssistantTextDelta && event.text.isNotEmpty) {
            emittedAnyText = true;
          }
          if (event is AssistantFinishEvent) {
            if (sawFinish) continue;
            sawFinish = true;
          }
          yield event;
        }
      }
    }

    final tail = buffer.replaceAll('\r', '').trim();
    if (tail.isNotEmpty) {
      for (final event in _parseStreamLine(tail)) {
        if (event is AssistantTextDelta && event.text.isNotEmpty) {
          emittedAnyText = true;
        }
        if (event is AssistantFinishEvent) {
          if (sawFinish) continue;
          sawFinish = true;
        }
        yield event;
      }
    }

    if (!emittedAnyText && !sawFinish) {
      yield const AssistantFinishEvent();
    }
  }

  List<AssistantStreamEvent> _parseStreamLine(String line) {
    if (line.startsWith(':') ||
        line.startsWith('event:') ||
        line.startsWith('id:') ||
        line.startsWith('retry:')) {
      return const [];
    }

    var payload = line;
    if (payload.startsWith('data:')) {
      payload = payload.substring(5).trim();
    }
    if (payload.isEmpty || payload == '[DONE]') {
      if (payload == '[DONE]') {
        return const [AssistantFinishEvent()];
      }
      return const [];
    }

    // AI SDK v1 text-stream lines: 0:"hello"
    if (payload.startsWith('0:')) {
      try {
        final decoded = jsonDecode(payload.substring(2));
        if (decoded is String && decoded.isNotEmpty) {
          return [AssistantTextDelta(decoded)];
        }
      } catch (_) {}
      return const [];
    }

    // AI SDK error line: 3:"message"
    if (payload.startsWith('3:')) {
      try {
        final decoded = jsonDecode(payload.substring(2));
        return [AssistantErrorEvent(decoded.toString())];
      } catch (_) {
        return [AssistantErrorEvent(payload.substring(2))];
      }
    }

    try {
      final decoded = jsonDecode(payload);
      if (decoded is! Map) return const [];
      final map = parseMap(decoded);
      return _parseJsonChunk(map);
    } catch (_) {
      return const [];
    }
  }

  List<AssistantStreamEvent> _parseJsonChunk(Map<String, dynamic> map) {
    final type = (map['type'] ?? '').toString().trim().toLowerCase();
    final innerPayload = map['payload'] is Map ? parseMap(map['payload']) : null;

    switch (type) {
      case 'text-delta':
      case 'text_delta':
      case 'response.output_text.delta':
        final text = (innerPayload?['text'] ??
                innerPayload?['delta'] ??
                map['textDelta'] ??
                map['delta'] ??
                map['text'] ??
                '')
            .toString();
        return text.isEmpty ? const [] : [AssistantTextDelta(text)];

      case 'tool-call':
      case 'tool_call':
      case 'tool-call-streaming-start':
      case 'tool-call-input-streaming-start':
      case 'tool-input-start':
      case 'tool-input-available':
        final toolName = (innerPayload?['toolName'] ??
                map['toolName'] ??
                map['name'] ??
                'tool')
            .toString();
        final callId =
            (innerPayload?['toolCallId'] ?? map['toolCallId'])?.toString();
        final title = (innerPayload?['title'] ?? map['title'])?.toString();
        return [
          AssistantToolCallEvent(
            toolName: toolName,
            callId: callId,
            title: title,
          ),
        ];

      case 'tool-result':
      case 'tool_result':
      case 'tool-output-available':
        final toolName = (innerPayload?['toolName'] ??
                map['toolName'] ??
                map['name'] ??
                'tool')
            .toString();
        final callId =
            (innerPayload?['toolCallId'] ?? map['toolCallId'])?.toString();
        final title = (innerPayload?['title'] ?? map['title'])?.toString();
        final nestedResult = innerPayload?['result'];
        final isError = innerPayload?['isError'] == true ||
            map['isError'] == true ||
            (nestedResult is Map && nestedResult['isError'] == true);
        return [
          AssistantToolResultEvent(
            toolName: toolName,
            callId: callId,
            title: title,
            isError: isError,
          ),
        ];

      case 'finish':
      case 'finish-step':
      case 'done':
        return type == 'finish' || type == 'done'
            ? const [AssistantFinishEvent()]
            : const [];

      case 'error':
        final errText = (innerPayload?['message'] ??
                innerPayload?['error'] ??
                map['error'] ??
                map['message'] ??
                'Terjadi kesalahan saat memproses jawaban asisten.')
            .toString();
        return [AssistantErrorEvent(errText)];

      default:
        // Fallback if chunk is direct text object without standard type.
        final directText = (map['textDelta'] ?? map['delta'])?.toString();
        if (directText != null && directText.isNotEmpty) {
          return [AssistantTextDelta(directText)];
        }
        return const [];
    }
  }

  String _extractGeneratedText(Map<String, dynamic> map) {
    final direct = map['text']?.toString();
    if (direct != null && direct.trim().isNotEmpty) {
      return direct;
    }
    final data = map['data'];
    if (data is Map) {
      final nested = data['text']?.toString();
      if (nested != null && nested.trim().isNotEmpty) {
        return nested;
      }
    }
    final response = map['response'];
    if (response is Map) {
      final messages = response['messages'];
      if (messages is List) {
        for (final item in messages.reversed) {
          if (item is Map) {
            final msg = AssistantMessage.tryFromApiJson(parseMap(item));
            if (msg != null && msg.role == AssistantRole.assistant) {
              return msg.content;
            }
          }
        }
      }
    }
    return '';
  }

  List<dynamic> _extractList(
    dynamic decoded, {
    required List<String> keys,
  }) {
    if (decoded is List) return decoded;
    if (decoded is Map) {
      final map = parseMap(decoded);
      for (final key in keys) {
        final candidate = map[key];
        if (candidate is List) return candidate;
      }
    }
    return const [];
  }

  Future<String?> _resolveResourceId() async {
    final store = _tokenStore;
    if (store == null) return null;
    try {
      final user = await store.readUser();
      if (user != null && user.id.trim().isNotEmpty) {
        return user.id.trim();
      }
    } catch (_) {}

    try {
      final token = await store.readAccessToken();
      if (token == null || token.trim().isEmpty) return null;
      final parts = token.split('.');
      if (parts.length < 2) return null;
      final normalized = base64Url.normalize(parts[1]);
      final decoded = jsonDecode(utf8.decode(base64Url.decode(normalized)));
      if (decoded is Map && decoded['sub'] != null) {
        final sub = decoded['sub'].toString().trim();
        if (sub.isNotEmpty) return sub;
      }
    } catch (_) {}
    return null;
  }
}
