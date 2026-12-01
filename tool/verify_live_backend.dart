import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

Future<void> main(List<String> args) async {
  final rawBaseUrl =
      (Platform.environment['FFF_API_BASE_URL'] ??
              Platform.environment['API_BASE_URL'] ??
              '')
          .trim();
  if (rawBaseUrl.isEmpty) {
    stderr.writeln(
      'Set FFF_API_BASE_URL or API_BASE_URL in the environment before running.',
    );
    exitCode = 64;
    return;
  }
  final baseUrl = rawBaseUrl.replaceAll(RegExp(r'/+$'), '');
  final email = Platform.environment['FFF_TEST_EMAIL']?.trim() ?? '';
  final password = Platform.environment['FFF_TEST_PASSWORD'] ?? '';
  final customPrompt = Platform.environment['FFF_AI_PROMPT']?.trim();

  final client = http.Client();
  var failures = 0;

  void pass(String label, [String detail = '']) {
    final suffix = detail.isEmpty ? '' : ' ($detail)';
    stdout.writeln('[PASS] $label$suffix');
  }

  void fail(String label, Object error) {
    failures++;
    stderr.writeln('[FAIL] $label -> $error');
  }

  try {
    stdout.writeln('=== FireFreeForest Live Backend Verification ===');
    stdout.writeln('Target: $baseUrl');

    // 1. /healthz
    try {
      final res = await client
          .get(Uri.parse('$baseUrl/healthz'))
          .timeout(const Duration(seconds: 15));
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      if (res.statusCode == 200 && body['status'] == 'ok') {
        pass('GET /healthz', '200 status=ok');
      } else {
        fail('GET /healthz', 'HTTP ${res.statusCode}: ${res.body}');
      }
    } catch (e) {
      fail('GET /healthz', e);
    }

    // 2. /readyz
    try {
      final res = await client
          .get(Uri.parse('$baseUrl/readyz'))
          .timeout(const Duration(seconds: 15));
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      final components = body['components'] as Map<String, dynamic>? ?? {};
      if (res.statusCode == 200 &&
          body['ready'] == true &&
          components['postgres'] == 'ok' &&
          components['redis'] == 'ok') {
        pass('GET /readyz', 'postgres=ok, redis=ok');
      } else {
        fail('GET /readyz', 'HTTP ${res.statusCode}: ${res.body}');
      }
    } catch (e) {
      fail('GET /readyz', e);
    }

    // 3. /docs/openapi.yaml contract check
    try {
      final res = await client
          .get(Uri.parse('$baseUrl/docs/openapi.yaml'))
          .timeout(const Duration(seconds: 20));
      final yaml = res.body;
      final requiredTokens = [
        '/devices/{deviceID}/telemetry/device',
        'GET_ALL_TELEMETRY',
        'LOW_BATTERY',
        'device_telemetry',
        '/mastra/api/agents/{agentId}/stream',
        '/mastra/api/memory/threads',
      ];
      final missing = requiredTokens.where((t) => !yaml.contains(t)).toList();
      if (res.statusCode == 200 && missing.isEmpty) {
        pass('GET /docs/openapi.yaml', '${yaml.length} bytes, all contracts present');
      } else {
        fail('GET /docs/openapi.yaml', 'HTTP ${res.statusCode}, missing=$missing');
      }
    } catch (e) {
      fail('GET /docs/openapi.yaml', e);
    }

    // 4. Unauthenticated guard checks
    for (final path in [
      '/api/v1/mastra/api/agents',
      '/api/v1/devices/nonexistent/telemetry/device',
    ]) {
      try {
        final res = await client
            .get(Uri.parse('$baseUrl$path'))
            .timeout(const Duration(seconds: 15));
        final decoded = jsonDecode(res.body) as Map<String, dynamic>;
        final err = decoded['error'] as Map<String, dynamic>? ?? {};
        if (res.statusCode == 401 && err['code'] == 'unauthorized') {
          pass('AUTH GUARD $path', '401 unauthorized');
        } else {
          fail('AUTH GUARD $path', 'HTTP ${res.statusCode}: ${res.body}');
        }
      } catch (e) {
        fail('AUTH GUARD $path', e);
      }
    }

    // 5. Login error envelope check (negative auth test)
    try {
      final res = await client
          .post(
            Uri.parse('$baseUrl/api/v1/auth/login'),
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({
              'email': 'invalid-probe@example.invalid',
              'password': 'WrongPassword123!',
            }),
          )
          .timeout(const Duration(seconds: 15));
      final decoded = jsonDecode(res.body) as Map<String, dynamic>;
      final err = decoded['error'] as Map<String, dynamic>? ?? {};
      if (res.statusCode == 401 &&
          (err['message']?.toString().isNotEmpty ?? false)) {
        pass('POST /api/v1/auth/login (invalid creds)', '401 ${err['code']}');
      } else {
        fail('POST /api/v1/auth/login (invalid creds)', 'HTTP ${res.statusCode}: ${res.body}');
      }
    } catch (e) {
      fail('POST /api/v1/auth/login (invalid creds)', e);
    }

    if (email.isEmpty || password.isEmpty) {
      stdout.writeln(
        '[INFO] FFF_TEST_EMAIL / FFF_TEST_PASSWORD not set; skipping authenticated REST, WebSocket, and live AI Assistant prompt test.',
      );
      stdout.writeln(
        '       To run full live E2E + AI prompt test: set FFF_TEST_EMAIL and FFF_TEST_PASSWORD and re-run `dart run tool/verify_live_backend.dart`.',
      );
      if (failures > 0) exitCode = 1;
      return;
    }

    // 6. Authenticated E2E flow
    late String accessToken;
    late String userId;
    try {
      final loginRes = await client
          .post(
            Uri.parse('$baseUrl/api/v1/auth/login'),
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({'email': email, 'password': password}),
          )
          .timeout(const Duration(seconds: 20));
      final decoded = jsonDecode(loginRes.body) as Map<String, dynamic>;
      if (loginRes.statusCode != 200) {
        fail('Authenticated login', 'HTTP ${loginRes.statusCode}: ${loginRes.body}');
        exitCode = 1;
        return;
      }
      final data = decoded['data'] as Map<String, dynamic>? ?? decoded;
      final tokens = data['tokens'] as Map<String, dynamic>? ?? data;
      final userMap = data['user'] as Map<String, dynamic>? ?? const {};
      userId = userMap['id']?.toString() ?? '';
      accessToken = tokens['access_token']?.toString() ?? '';
      if (accessToken.isEmpty) {
        fail('Authenticated login', 'Missing access_token in response');
        exitCode = 1;
        return;
      }
      pass('Authenticated login', 'token acquired (userId=$userId)');
    } catch (e) {
      fail('Authenticated login', e);
      exitCode = 1;
      return;
    }

    final authHeaders = <String, String>{
      'Authorization': 'Bearer $accessToken',
      'Accept': 'application/json',
      'Content-Type': 'application/json',
    };

    String? firstDeviceId;
    try {
      final devRes = await client
          .get(Uri.parse('$baseUrl/api/v1/devices?per_page=10'), headers: authHeaders)
          .timeout(const Duration(seconds: 20));
      final devBody = jsonDecode(devRes.body) as Map<String, dynamic>;
      final rawData = devBody['data'];
      final items = rawData is List
          ? rawData
          : (rawData is Map<String, dynamic>
              ? (rawData['items'] as List? ?? const [])
              : (devBody['items'] as List? ?? const []));
      if (devRes.statusCode == 200) {
        pass('GET /api/v1/devices', '${items.length} device(s)');
        if (items.isNotEmpty) {
          final first = items.first as Map<String, dynamic>;
          firstDeviceId = first['device_id']?.toString();
        }
      } else {
        fail('GET /api/v1/devices', 'HTTP ${devRes.statusCode}: ${devRes.body}');
      }
    } catch (e) {
      fail('GET /api/v1/devices', e);
    }

    if (firstDeviceId != null && firstDeviceId.isNotEmpty) {
      for (final suffix in ['status', 'telemetry/latest', 'telemetry/device']) {
        try {
          final res = await client
              .get(
                Uri.parse('$baseUrl/api/v1/devices/$firstDeviceId/$suffix'),
                headers: authHeaders,
              )
              .timeout(const Duration(seconds: 20));
          if (res.statusCode == 200) {
            pass('GET /devices/$firstDeviceId/$suffix', '200 OK (${res.body.length} chars)');
            final preview = res.body.length > 350 ? res.body.substring(0, 350) : res.body;
            stdout.writeln('  [$suffix]: $preview');
          } else {
            fail('GET /devices/$firstDeviceId/$suffix', 'HTTP ${res.statusCode}: ${res.body}');
          }
        } catch (e) {
          fail('GET /devices/$firstDeviceId/$suffix', e);
        }
      }
    }

    // 7. WebSocket ticket & live connection
    try {
      final ticketRes = await client
          .post(Uri.parse('$baseUrl/api/v1/realtime/ticket'), headers: authHeaders)
          .timeout(const Duration(seconds: 15));
      final ticketMap = jsonDecode(ticketRes.body) as Map<String, dynamic>;
      final ticketData = ticketMap['data'] as Map<String, dynamic>? ?? ticketMap;
      final ticket = ticketData['ticket']?.toString() ?? '';
      if (ticketRes.statusCode == 200 && ticket.isNotEmpty) {
        final wsScheme = baseUrl.startsWith('https://') ? 'wss://' : 'ws://';
        final hostPart = baseUrl.replaceFirst(RegExp(r'^https?://'), '');
        final ws = await WebSocket.connect(
          '$wsScheme$hostPart/api/v1/ws?ticket=$ticket',
        ).timeout(const Duration(seconds: 15));
        final firstFrame = await ws.first.timeout(const Duration(seconds: 10));
        await ws.close();
        pass('WebSocket /api/v1/ws', 'received: $firstFrame');
      } else {
        fail('POST /api/v1/realtime/ticket', 'HTTP ${ticketRes.statusCode}: ${ticketRes.body}');
      }
    } catch (e) {
      fail('WebSocket /api/v1/ws', e);
    }

    // 8. Mastra AI Assistant E2E (agent metadata + thread + live stream prompt + persistence + cleanup)
    String? threadId;
    try {
      final agentRes = await client
          .get(
            Uri.parse('$baseUrl/api/v1/mastra/api/agents/fff-data-analyst'),
            headers: authHeaders,
          )
          .timeout(const Duration(seconds: 20));
      if (agentRes.statusCode == 200) {
        pass('GET /api/v1/mastra/api/agents/fff-data-analyst', '200 OK');
      } else {
        fail('GET /api/v1/mastra/api/agents/fff-data-analyst', 'HTTP ${agentRes.statusCode}: ${agentRes.body}');
      }

      final threadRes = await client
          .post(
            Uri.parse('$baseUrl/api/v1/mastra/api/memory/threads?agentId=fff-data-analyst'),
            headers: authHeaders,
            body: jsonEncode({
              'threadId': 'thr_verify_${DateTime.now().millisecondsSinceEpoch}',
              'resourceId': userId,
              'title': 'Verifikasi Otomatis Mobile',
            }),
          )
          .timeout(const Duration(seconds: 20));
      final threadMap = jsonDecode(threadRes.body) as Map<String, dynamic>;
      threadId = threadMap['id']?.toString() ??
          (threadMap['thread'] is Map ? (threadMap['thread'] as Map)['id']?.toString() : null);
      if ((threadRes.statusCode == 200 || threadRes.statusCode == 201) &&
          threadId != null &&
          threadId.isNotEmpty) {
        pass('POST /api/v1/mastra/api/memory/threads', 'thread=$threadId');
      } else {
        fail('POST /api/v1/mastra/api/memory/threads', 'HTTP ${threadRes.statusCode}: ${threadRes.body}');
      }

      if (threadId != null) {
        final patchRes = await client
            .patch(
              Uri.parse('$baseUrl/api/v1/mastra/api/memory/threads/$threadId?agentId=fff-data-analyst'),
              headers: authHeaders,
              body: jsonEncode({'title': 'Verifikasi Otomatis Renamed'}),
            )
            .timeout(const Duration(seconds: 15));
        if (patchRes.statusCode >= 200 && patchRes.statusCode < 300) {
          pass('PATCH /memory/threads/$threadId', '${patchRes.statusCode} OK');
        } else {
          fail('PATCH /memory/threads/$threadId', 'HTTP ${patchRes.statusCode}: ${patchRes.body}');
        }

        final prompt = customPrompt ??
            'Sebutkan daftar perangkat yang terdaftar saat ini beserta status koneksinya secara singkat.';
        final req = http.Request(
          'POST',
          Uri.parse('$baseUrl/api/v1/mastra/api/agents/fff-data-analyst/stream'),
        );
        req.headers.addAll({
          ...authHeaders,
          'Accept': 'text/event-stream, application/json',
        });
        req.body = jsonEncode({
          'messages': [
            {'role': 'user', 'content': prompt},
          ],
          'memory': {'thread': threadId},
        });
        final sw = Stopwatch()..start();
        final streamed = await client.send(req).timeout(const Duration(seconds: 60));
        if (streamed.statusCode >= 200 && streamed.statusCode < 300) {
          final rawBuffer = StringBuffer();
          var chunkCount = 0;
          try {
            await for (final chunk in streamed.stream
                .transform(utf8.decoder)
                .timeout(const Duration(seconds: 60))) {
              chunkCount++;
              rawBuffer.write(chunk);
              if (chunkCount <= 5) {
                final preview = chunk.replaceAll('\n', r'\n').replaceAll('\x1E', r'\x1E');
                stdout.writeln(
                  '  [stream chunk #$chunkCount @ ${sw.elapsedMilliseconds}ms]: '
                  '${preview.length > 160 ? preview.substring(0, 160) : preview}',
                );
              }
            }
            pass(
              'POST /api/v1/mastra/api/agents/fff-data-analyst/stream',
              '${rawBuffer.length} chars in $chunkCount chunks (${sw.elapsedMilliseconds}ms), contentType=${streamed.headers['content-type']}',
            );
          } catch (e) {
            fail(
              'AI Stream (${sw.elapsedMilliseconds}ms, $chunkCount chunks, ${rawBuffer.length} chars received)',
              e,
            );
          }
          final raw = rawBuffer.toString();
          if (raw.isNotEmpty) {
            final seenTypes = <String, String>{};
            for (final line in raw.split('\n')) {
              final trimmed = line.trim();
              if (!trimmed.startsWith('data:')) continue;
              final payload = trimmed.substring(5).trim();
              if (payload.isEmpty || payload == '[DONE]') continue;
              try {
                final m = jsonDecode(payload);
                if (m is Map && m['type'] != null) {
                  final t = m['type'].toString();
                  seenTypes.putIfAbsent(
                    t,
                    () => payload.length > 220 ? payload.substring(0, 220) : payload,
                  );
                }
              } catch (_) {}
            }
            stdout.writeln('--- AI Stream Event Types (${seenTypes.length}) ---');
            seenTypes.forEach((k, v) => stdout.writeln('  [$k]: $v'));
            stdout.writeln('--------------------------------------------');
          }
        } else {
          final errBody = await streamed.stream.bytesToString();
          fail('AI Stream', 'HTTP ${streamed.statusCode}: $errBody');
        }

        final msgRes = await client
            .get(
              Uri.parse('$baseUrl/api/v1/mastra/api/memory/threads/$threadId/messages?agentId=fff-data-analyst'),
              headers: authHeaders,
            )
            .timeout(const Duration(seconds: 20));
        if (msgRes.statusCode == 200) {
          pass('GET /memory/threads/$threadId/messages', '200 OK (${msgRes.body.length} chars)');
          final msgJson = jsonDecode(msgRes.body) as Map<String, dynamic>;
          final msgs = msgJson['messages'] as List? ?? const [];
          stdout.writeln('--- Thread Messages Structure (${msgs.length} msgs) ---');
          for (final m in msgs) {
            if (m is! Map) continue;
            final role = m['role'];
            final content = m['content'];
            if (content is Map) {
              final parts = content['parts'] as List? ?? const [];
              final partTypes = parts
                  .whereType<Map>()
                  .map((p) => p['type']?.toString() ?? '?')
                  .toList();
              stdout.writeln(
                '  role=$role format=${content['format']} keys=${content.keys.toList()} partTypes=$partTypes',
              );
              for (final p in parts.whereType<Map>()) {
                if (p['type'] == 'text') {
                  final txt = (p['text'] ?? '').toString().replaceAll('\n', ' ');
                  stdout.writeln(
                    '    text part (${txt.length} chars): ${txt.length > 140 ? txt.substring(0, 140) : txt}',
                  );
                } else if (p['type'] == 'tool-invocation') {
                  stdout.writeln('    tool-invocation keys=${p.keys.toList()}');
                }
              }
            } else {
              stdout.writeln('  role=$role contentType=${content.runtimeType}');
            }
          }
          stdout.writeln('-------------------------------------------------');
        } else {
          fail('GET /memory/threads/$threadId/messages', 'HTTP ${msgRes.statusCode}: ${msgRes.body}');
        }

        final listThreadsRes = await client
            .get(
              Uri.parse('$baseUrl/api/v1/mastra/api/memory/threads?agentId=fff-data-analyst'),
              headers: authHeaders,
            )
            .timeout(const Duration(seconds: 20));
        if (listThreadsRes.statusCode == 200) {
          pass('GET /api/v1/mastra/api/memory/threads', '200 OK (${listThreadsRes.body.length} chars)');
          stdout.writeln('--- Threads List Preview (first 500 chars) ---');
          stdout.writeln(
            listThreadsRes.body.length > 500
                ? listThreadsRes.body.substring(0, 500)
                : listThreadsRes.body,
          );
          stdout.writeln('----------------------------------------------');
        } else {
          fail('GET /api/v1/mastra/api/memory/threads', 'HTTP ${listThreadsRes.statusCode}: ${listThreadsRes.body}');
        }
      }
    } catch (e) {
      fail('Mastra AI Assistant E2E', e);
    } finally {
      if (threadId != null) {
        try {
          final delRes = await client
              .delete(
                Uri.parse('$baseUrl/api/v1/mastra/api/memory/threads/$threadId?agentId=fff-data-analyst'),
                headers: authHeaders,
              )
              .timeout(const Duration(seconds: 15));
          if (delRes.statusCode >= 200 && delRes.statusCode < 300) {
            pass('DELETE /memory/threads/$threadId', '${delRes.statusCode} OK');
          } else {
            fail('DELETE /memory/threads/$threadId', 'HTTP ${delRes.statusCode}: ${delRes.body}');
          }
        } catch (e) {
          fail('DELETE /memory/threads/$threadId', e);
        }
      }
    }
  } finally {
    client.close();
  }

  if (failures > 0) {
    stderr.writeln('Verification finished with $failures failure(s).');
    exitCode = 1;
  } else {
    stdout.writeln('Verification finished cleanly with 0 failures.');
  }
}
