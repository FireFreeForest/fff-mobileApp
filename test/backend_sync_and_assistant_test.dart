import 'dart:async';
import 'dart:convert';

import 'package:firefreeforest/app/router.dart';
import 'package:firefreeforest/core/network/api_client.dart';
import 'package:firefreeforest/core/network/api_exception.dart';
import 'package:firefreeforest/core/storage/app_settings_store.dart';
import 'package:firefreeforest/core/storage/secure_token_store.dart';
import 'package:firefreeforest/core/theme/theme_controller.dart';
import 'package:firefreeforest/data/assistant_repository.dart';
import 'package:firefreeforest/data/command_repository.dart';
import 'package:firefreeforest/data/dashboard_repository.dart';
import 'package:firefreeforest/data/device_repository.dart';
import 'package:firefreeforest/data/event_repository.dart';
import 'package:firefreeforest/features/analytics/analytics_screen.dart';
import 'package:firefreeforest/features/assistant/assistant_screen.dart';
import 'package:firefreeforest/features/history/event_detail_sheet.dart';
import 'package:firefreeforest/features/nodes/node_detail_screen.dart';
import 'package:firefreeforest/features/settings/settings_screen.dart';
import 'package:firefreeforest/features/status/status_screen.dart';
import 'package:firefreeforest/models/assistant.dart';
import 'package:firefreeforest/models/command.dart';
import 'package:firefreeforest/models/dashboard_summary.dart';
import 'package:firefreeforest/models/device.dart';
import 'package:firefreeforest/models/device_status.dart';
import 'package:firefreeforest/models/event.dart';
import 'package:firefreeforest/models/paginated.dart';
import 'package:firefreeforest/models/realtime_event.dart';
import 'package:firefreeforest/models/telemetry.dart';
import 'package:firefreeforest/models/user.dart';
import 'package:firefreeforest/services/local_notification_service.dart';
import 'package:firefreeforest/services/realtime_service.dart';
import 'package:firefreeforest/services/realtime_updater.dart';
import 'package:firefreeforest/state/auth_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mocktail/mocktail.dart';
import 'package:provider/provider.dart';

class _MockTokenStore extends Mock implements SecureTokenStore {}

class _MockDeviceRepo extends Mock implements DeviceRepository {}

class _MockCommandRepo extends Mock implements CommandRepository {}

class _MockEventRepo extends Mock implements EventRepository {}

class _MockAssistantRepo extends Mock implements AssistantRepository {}

class _MockDashboardRepo extends Mock implements DashboardRepository {}

class _FakeRealtimeService implements RealtimeService {
  final _events = StreamController<RealtimeEvent>.broadcast();

  @override
  Stream<RealtimeEvent> get events => _events.stream;

  @override
  Future<void> start() async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> updateApiBaseUrl(String baseUrl) async {}

  @override
  void dispose() {
    unawaited(_events.close());
  }
}

class _FakeAuthController extends ChangeNotifier implements AuthController {
  _FakeAuthController({this.canOperateValue = true});

  final bool canOperateValue;

  @override
  AuthStatus get status => AuthStatus.authenticated;

  @override
  User? get user => const User(
    id: 'user-1',
    name: 'Petugas Lapangan',
    email: 'petugas@example.com',
    role: UserRole.petugas,
    isActive: true,
  );

  @override
  bool get isLoading => false;

  @override
  String? get errorMessage => null;

  @override
  bool get isAuthenticated => true;

  @override
  bool get canOperate => canOperateValue;

  @override
  bool get canResolve => true;

  @override
  bool get canManageDevices => false;

  @override
  Future<void> bootstrap() async {}

  @override
  Future<bool> login({required String email, required String password}) async =>
      true;

  @override
  Future<void> logout() async {}

  @override
  Future<void> resetSessionForServerChange() async {}

  @override
  void handleSessionExpired() {}

  @override
  void clearError() {}
}

void main() {
  group('Device telemetry, realtime, commands, and LOW_BATTERY sync', () {
    test(
      'DeviceStatus parses device_telemetry and realtime updater updates it',
      () {
        final initial = DeviceStatus.fromJson({
          'device': {
            'id': 'uuid-1',
            'device_id': 'FFF-01',
            'name': 'Pos Sebangau',
            'location_name': 'Sebangau',
            'status': 'online',
            'firmware_version': '1.0.0',
          },
          'connection': 'online',
          'risk_level': 'NORMAL',
          'device_telemetry': {
            'id': 'td-1',
            'device_id': 'uuid-1',
            'firmware_version': '1.0.0',
            'wifi_rssi': -64,
            'battery_voltage': 3.92,
            'battery_percentage': 78,
            'recorded_at': '2026-11-30T08:00:00Z',
          },
        });

        expect(initial.deviceTelemetry, isNotNull);
        expect(initial.deviceTelemetry!.batteryPercentage, 78);
        expect(initial.deviceTelemetry!.wifiRssi, -64);
        expect(initial.deviceTelemetry!.wifiSignalLabel, 'Cukup');
        expect(initial.deviceTelemetry!.isBatteryLow, isFalse);

        final rtEvent = RealtimeEvent.tryParse({
          'type': 'telemetry.device',
          'device_id': 'FFF-01',
          'ts': '2026-11-30T08:05:00Z',
          'data': {
            'device_id': 'FFF-01',
            'telemetry': {
              'id': 'td-2',
              'device_id': 'uuid-1',
              'firmware_version': '1.1.0',
              'wifi_rssi': -55,
              'battery_voltage': 3.45,
              'battery_percentage': 16,
              'received_at': '2026-11-30T08:05:00Z',
            },
          },
        });

        expect(rtEvent, isNotNull);
        expect(rtEvent!.type, RealtimeTypes.telemetryDevice);
        expect(rtEvent.isTelemetry, isTrue);

        final updated = applyRealtimeToStatus(initial, rtEvent);
        expect(updated.deviceTelemetry?.batteryPercentage, 16);
        expect(updated.deviceTelemetry?.isBatteryLow, isTrue);
        expect(updated.deviceTelemetry?.wifiSignalLabel, 'Bagus');
        expect(updated.device.firmwareVersion, '1.1.0');
      },
    );

    test('LOW_BATTERY maps to friendly label and warning notification channel', () {
      final event = Event.fromJson({
        'id': 'ev-low-bat',
        'device_id': 'uuid-1',
        'event_type': 'LOW_BATTERY',
        'severity': 'WARNING',
        'status': 'OPEN',
        'message': 'Baterai perangkat lemah (di bawah 20%).',
      });

      expect(event.typeLabel, 'Baterai perangkat lemah');
      expect(
        FireAlertChannel.fromEventType('LOW_BATTERY'),
        FireAlertChannel.warning,
      );
    });

    test(
      'DeviceRepository & CommandRepository call device telemetry and GET_ALL_TELEMETRY',
      () async {
        final tokenStore = _MockTokenStore();
        when(() => tokenStore.readAccessToken()).thenAnswer((_) async => 'jwt');

        final requests = <http.Request>[];
        final client = MockClient((req) async {
          requests.add(req);
          if (req.url.path == '/api/v1/devices/FFF-01/telemetry/latest') {
            return http.Response(
              jsonEncode({
                'data': {
                  'device': {
                    'id': 'uuid-1',
                    'device_id': 'FFF-01',
                    'name': 'Pos 1',
                    'location_name': 'Hutan A',
                    'status': 'online',
                    'firmware_version': '1.2.0',
                  },
                  'risk_level': 'NORMAL',
                  'device_telemetry': {
                    'id': 'td-latest',
                    'device_id': 'uuid-1',
                    'firmware_version': '1.2.0',
                    'wifi_rssi': -58,
                    'battery_voltage': 4.1,
                    'battery_percentage': 91,
                  },
                },
              }),
              200,
            );
          }
          if (req.url.path == '/api/v1/devices/FFF-01/telemetry/device') {
            return http.Response(
              jsonEncode({
                'data': [
                  {
                    'id': 'td-1',
                    'device_id': 'uuid-1',
                    'firmware_version': '1.2.0',
                    'wifi_rssi': -58,
                    'battery_voltage': 4.1,
                    'battery_percentage': 91,
                  },
                ],
                'meta': {'page': 1, 'per_page': 20, 'total': 1},
              }),
              200,
            );
          }
          if (req.url.path == '/api/v1/devices/FFF-01/commands') {
            return http.Response(
              jsonEncode({
                'data': {
                  'id': 'cmd-uuid',
                  'command_id': 'CMD-TELEM-1',
                  'device_id': 'uuid-1',
                  'action': 'GET_ALL_TELEMETRY',
                  'payload': {},
                  'status': 'PENDING',
                  'origin': 'manual',
                },
              }),
              202,
            );
          }
          return http.Response('{}', 404);
        });

        final api = ApiClient(
          baseUrl: 'https://api.example.com',
          tokenStore: tokenStore,
          httpClient: client,
        );
        final deviceRepo = DeviceRepository(apiClient: api);
        final cmdRepo = CommandRepository(apiClient: api);

        final latest = await deviceRepo.getLatest('FFF-01');
        expect(latest.deviceTelemetry?.batteryPercentage, 91);

        final history = await deviceRepo.listDeviceTelemetry('FFF-01');
        expect(history.items.single.wifiRssi, -58);

        final cmd = await cmdRepo.requestTelemetryRefresh(deviceId: 'FFF-01');
        expect(cmd.action, 'GET_ALL_TELEMETRY');
        expect(cmd.commandId, 'CMD-TELEM-1');
        final postBody =
            jsonDecode(requests.last.body) as Map<String, dynamic>;
        expect(postBody['action'], 'GET_ALL_TELEMETRY');
        expect(postBody['payload'], isEmpty);
      },
    );

    testWidgets(
      'NodeDetailScreen renders Kesehatan perangkat and triggers GET_ALL_TELEMETRY',
      (tester) async {
        final deviceRepo = _MockDeviceRepo();
        final commandRepo = _MockCommandRepo();
        final now = DateTime.now().toUtc();

        final status = DeviceStatus(
          device: Device(
            id: 'uuid-1',
            deviceId: 'FFF-01',
            name: 'Pos Sebangau',
            locationName: 'Sebangau',
            status: DeviceConnection.online,
            firmwareVersion: '1.2.3',
            lastSeenAt: now,
          ),
          connection: DeviceConnection.online,
          riskLevel: RiskLevel.normal,
          lastSeenAt: now,
          environment: TelemetryEnvironment(
            id: 1,
            deviceId: 'uuid-1',
            temperature: 29.4,
            humidity: 70.0,
            soilMoisture: 450,
            receivedAt: now,
          ),
          fire: TelemetryFire(
            id: 2,
            deviceId: 'uuid-1',
            smokeLevel: 120,
            flameDetected: false,
            pump: false,
            buzzer: false,
            receivedAt: now,
          ),
          deviceTelemetry: TelemetryDevice(
            id: 3,
            deviceId: 'uuid-1',
            firmwareVersion: '1.2.3',
            wifiRssi: -62,
            batteryVoltage: 3.55,
            batteryPercentage: 18,
            receivedAt: now,
          ),
        );

        when(() => deviceRepo.getStatus('FFF-01')).thenAnswer((_) async => status);
        when(() => deviceRepo.listFireHistory('FFF-01', perPage: 30))
            .thenAnswer(
              (_) async => const Paginated<TelemetryFire>(
                items: [],
                page: 1,
                perPage: 30,
                total: 0,
              ),
            );
        when(
          () => deviceRepo.listDeviceTelemetry('FFF-01', perPage: 30),
        ).thenAnswer(
          (_) async => Paginated<TelemetryDevice>(
            items: [
              TelemetryDevice(
                id: 3,
                deviceId: 'uuid-1',
                firmwareVersion: '1.2.3',
                wifiRssi: -62,
                batteryVoltage: 3.55,
                batteryPercentage: 18,
                receivedAt: now,
              ),
            ],
            page: 1,
            perPage: 30,
            total: 1,
          ),
        );
        when(() => commandRepo.requestTelemetryRefresh(deviceId: 'FFF-01'))
            .thenAnswer(
              (_) async => const Command(
                id: 'cmd-1',
                commandId: 'CMD-REFRESH-1',
                deviceId: 'uuid-1',
                action: 'GET_ALL_TELEMETRY',
                payload: {},
                status: CommandStatus.pending,
                origin: 'manual',
              ),
            );

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider<AuthController>.value(
                value: _FakeAuthController(canOperateValue: true),
              ),
              Provider<DeviceRepository>.value(value: deviceRepo),
              Provider<CommandRepository>.value(value: commandRepo),
              Provider<RealtimeService>.value(value: _FakeRealtimeService()),
            ],
            child: const MaterialApp(home: NodeDetailScreen(deviceId: 'FFF-01')),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('18%'), findsOneWidget);
        expect(find.text('-62 dBm'), findsOneWidget);
        expect(find.text('Tarik telemetri'), findsOneWidget);
        expect(find.text('Lihat riwayat baterai & WiFi'), findsOneWidget);

        await tester.tap(find.text('Tarik telemetri'));
        await tester.pumpAndSettle();

        verify(
          () => commandRepo.requestTelemetryRefresh(deviceId: 'FFF-01'),
        ).called(1);

        // Open device telemetry history modal backed by listDeviceTelemetry
        await tester.tap(find.text('Lihat riwayat baterai & WiFi'));
        await tester.pumpAndSettle();

        verify(
          () => deviceRepo.listDeviceTelemetry('FFF-01', perPage: 30),
        ).called(1);
        expect(find.text('Riwayat Kesehatan Perangkat'), findsOneWidget);
        expect(find.text('18% (3.55 V) · -62 dBm'), findsOneWidget);
        expect(find.textContaining('FW 1.2.3'), findsOneWidget);

        // Close bottom sheet and scroll to INFORMASI NODE for firmware version
        Navigator.of(
          tester.element(find.text('Riwayat Kesehatan Perangkat')),
        ).pop();
        await tester.pumpAndSettle();

        await tester.scrollUntilVisible(
          find.text('1.2.3'),
          250,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.text('1.2.3'), findsOneWidget);
      },
    );

    testWidgets(
      'EventDetailSheet shows event metadata snapshot with command source, flame_level, and command_id',
      (tester) async {
        final eventRepo = _MockEventRepo();
        final event = Event.fromJson({
          'id': 'ev-1',
          'device_id': 'uuid-1',
          'event_type': 'LOW_BATTERY',
          'severity': 'WARNING',
          'status': 'OPEN',
          'message': 'Baterai perangkat lemah (di bawah 20%).',
          'created_at': '2026-11-30T08:00:00Z',
          'metadata': {
            'metadata_source': 'command',
            'captured_at': '2026-11-30T08:00:00Z',
            'command_id': 'CMD-99',
            'battery_percentage': 15,
            'battery_voltage': 3.42,
            'wifi_rssi': -67,
            'firmware_version': '1.2.3',
            'temperature': 31.2,
            'flame_level': 45,
          },
          'device': {
            'id': 'uuid-1',
            'device_id': 'FFF-01',
            'name': 'Pos Sebangau',
            'location_name': 'Sebangau',
            'status': 'online',
            'firmware_version': '1.2.3',
          },
        });

        when(() => eventRepo.getEvent('ev-1')).thenAnswer((_) async => event);
        when(() => eventRepo.listTimeline('ev-1')).thenAnswer(
          (_) async => const Paginated<EventTimeline>(
            items: [],
            page: 1,
            perPage: 20,
            total: 0,
          ),
        );

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider<AuthController>.value(
                value: _FakeAuthController(),
              ),
              Provider<EventRepository>.value(value: eventRepo),
            ],
            child: MaterialApp(
              home: Scaffold(
                body: EventDetailSheet(
                  event: event,
                  device: event.device,
                  onUpdated: (_) {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Baterai perangkat lemah'), findsOneWidget);
        expect(find.text('Snapshot Telemetri'), findsOneWidget);
        expect(find.text('Refresh langsung'), findsOneWidget);
        expect(find.text('15% (3.42 V)'), findsOneWidget);
        expect(find.text('-67 dBm'), findsOneWidget);
        expect(find.text('45 ADC'), findsOneWidget);
        expect(find.text('CMD-99'), findsOneWidget);
      },
    );
  });

  group('AssistantRepository & AssistantScreen', () {
    test(
      'AssistantRepository parses threads, Mastra format:2 messages, SSE stream, and \\x1E chunks',
      () async {
        final tokenStore = _MockTokenStore();
        // Valid base64url JWT payload {"sub":"user-123"} so _resolveResourceId works even without readUser.
        final jwtPayload = base64Url
            .encode(utf8.encode(jsonEncode({'sub': 'user-123'})))
            .replaceAll('=', '');
        when(
          () => tokenStore.readAccessToken(),
        ).thenAnswer((_) async => 'hdr.$jwtPayload.sig');
        when(() => tokenStore.readUser()).thenAnswer((_) async => null);

        var callIndex = 0;
        final capturedBodies = <Map<String, dynamic>>[];
        final capturedUris = <Uri>[];

        final client = MockClient.streaming((request, bodyStream) async {
          callIndex++;
          capturedUris.add(request.url);
          final rawBody = await utf8.decodeStream(bodyStream);
          if (rawBody.isNotEmpty) {
            capturedBodies.add(jsonDecode(rawBody) as Map<String, dynamic>);
          }

          if (request.url.path == '/api/v1/mastra/api/memory/threads' &&
              request.method == 'POST') {
            return http.StreamedResponse(
              Stream.value(
                utf8.encode(
                  jsonEncode({
                    'id': 'thread-1',
                    'title': 'Cek node',
                    'createdAt': '2026-11-30T08:00:00Z',
                  }),
                ),
              ),
              200,
              headers: {'content-type': 'application/json'},
            );
          }

          if (request.url.path ==
                  '/api/v1/mastra/api/memory/threads/thread-1/messages' &&
              request.method == 'GET') {
            return http.StreamedResponse(
              Stream.value(
                utf8.encode(
                  jsonEncode({
                    'messages': [
                      {
                        'id': 'm1',
                        'role': 'user',
                        'content': {
                          'format': 2,
                          'parts': [
                            {'type': 'text', 'text': 'Halo'},
                          ],
                        },
                      },
                      {
                        'id': 'm2',
                        'role': 'assistant',
                        'content': {
                          'format': 2,
                          'parts': [
                            {'type': 'step-start'},
                            {'type': 'reasoning', 'reasoning': 'internal'},
                            {
                              'type': 'tool-invocation',
                              'toolInvocation': {
                                'toolCallId': 'call-1',
                                'toolName': 'get-devices',
                                'state': 'result',
                                'result': {'isError': false},
                              },
                              'title': 'Daftar Perangkat',
                            },
                            {'type': 'text', 'text': 'Semua node terpantau normal.'},
                          ],
                        },
                      },
                    ],
                  }),
                ),
              ),
              200,
              headers: {'content-type': 'application/json'},
            );
          }

          if (request.url.path ==
              '/api/v1/mastra/api/agents/fff-data-analyst/stream') {
            if (callIndex == 3) {
              // Standard SSE stream with tool-call-input-streaming-start + title + nested result.isError
              final sse = [
                'data: {"type":"tool-call-input-streaming-start","payload":{"toolCallId":"call-1","toolName":"get-devices","title":"Daftar Perangkat"}}\n\n',
                'data: {"type":"tool-call","payload":{"toolCallId":"call-1","toolName":"get-devices"}}\n\n',
                'data: {"type":"tool-result","payload":{"toolCallId":"call-1","toolName":"get-devices","result":{"isError":true}}}\n\n',
                'data: {"type":"text-delta","payload":{"text":"Halo "}}\n\n',
                'data: {"type":"text-delta","payload":{"text":"**petugas**"}}\n\n',
                'data: {"type":"finish","payload":{"reason":"stop"}}\n\n',
                'data: [DONE]\n\n',
              ].join();
              return http.StreamedResponse(
                Stream.value(utf8.encode(sse)),
                200,
                headers: {'content-type': 'text/event-stream'},
              );
            }
            // Mastra Hono \x1E stream
            final rs =
                '\x1E{"type":"text-delta","payload":{"text":"Ringkasan OK"}}\n\x1E{"type":"finish"}\n';
            return http.StreamedResponse(
              Stream.value(utf8.encode(rs)),
              200,
              headers: {'content-type': 'text/plain'},
            );
          }

          return http.StreamedResponse(const Stream.empty(), 404);
        });

        final api = ApiClient(
          baseUrl: 'https://api.example.com',
          tokenStore: tokenStore,
          httpClient: client,
        );
        final repo = AssistantRepository(
          apiClient: api,
          tokenStore: tokenStore,
        );

        final thread = await repo.createThread(
          threadId: 'thread-1',
          title: 'Cek node',
        );
        expect(thread.id, 'thread-1');
        expect(capturedUris.first.queryParameters['agentId'], 'fff-data-analyst');
        expect(capturedBodies.first['resourceId'], 'user-123');

        final messages = await repo.listMessages('thread-1');
        expect(messages.length, 2);
        expect(messages.first.content, 'Halo');
        expect(messages.last.content, 'Semua node terpantau normal.');
        expect(messages.last.toolSteps.single.friendlyLabel, 'Daftar Perangkat');
        expect(
          capturedUris[1].queryParameters['agentId'],
          'fff-data-analyst',
        );

        final sseEvents = await repo
            .streamReply(prompt: 'Status?', threadId: 'thread-1')
            .toList();
        final toolCalls = sseEvents.whereType<AssistantToolCallEvent>().toList();
        expect(toolCalls.length, 2);
        expect(toolCalls.first.title, 'Daftar Perangkat');
        final toolResult = sseEvents.whereType<AssistantToolResultEvent>().single;
        expect(toolResult.isError, isTrue);
        expect(
          sseEvents.whereType<AssistantTextDelta>().map((e) => e.text).join(),
          'Halo **petugas**',
        );
        final streamBody = capturedBodies.last;
        final mem = streamBody['memory'] as Map<String, dynamic>;
        expect(mem['thread'], 'thread-1');
        expect(mem.containsKey('resource'), isFalse);

        final rsEvents = await repo
            .streamReply(prompt: 'Ringkas', threadId: 'thread-1')
            .toList();
        expect(
          rsEvents.whereType<AssistantTextDelta>().map((e) => e.text).join(),
          'Ringkasan OK',
        );
      },
    );

    test('AssistantRepository surfaces 429 Retry-After cleanly', () async {
      final tokenStore = _MockTokenStore();
      when(() => tokenStore.readAccessToken()).thenAnswer((_) async => 'jwt');

      final client = MockClient.streaming((request, _) async {
        return http.StreamedResponse(
          Stream.value(
            utf8.encode(
              jsonEncode({
                'error': {
                  'code': 'rate_limited',
                  'message': 'Terlalu banyak permintaan asisten.',
                },
              }),
            ),
          ),
          429,
          headers: {
            'content-type': 'application/json',
            'retry-after': '12',
          },
        );
      });

      final api = ApiClient(
        baseUrl: 'https://api.example.com',
        tokenStore: tokenStore,
        httpClient: client,
      );
      final repo = AssistantRepository(apiClient: api);

      await expectLater(
        repo.streamReply(prompt: 'Tes', threadId: 'thread-1').toList(),
        throwsA(
          isA<ApiException>()
              .having((e) => e.isRateLimited, 'isRateLimited', isTrue)
              .having((e) => e.retryAfterSeconds, 'retryAfterSeconds', 12),
        ),
      );
    });

    testWidgets(
      'AssistantScreen shows starter prompts and streams reply with tool step',
      (tester) async {
        final repo = _MockAssistantRepo();
        when(() => repo.getAgent()).thenAnswer(
          (_) async => const AssistantAgent(
            id: 'fff-data-analyst',
            name: 'Fire Free Forest Data Analyst',
            description: 'Analis telemetri hutan',
          ),
        );
        when(() => repo.listThreads()).thenAnswer((_) async => const []);
        when(
          () => repo.createThread(
            threadId: any(named: 'threadId'),
            title: any(named: 'title'),
          ),
        ).thenAnswer(
          (_) async => const AssistantThread(id: 'th-new', title: 'Ringkasan'),
        );
        when(
          () => repo.streamReply(
            prompt: any(named: 'prompt'),
            threadId: any(named: 'threadId'),
            agentId: any(named: 'agentId'),
          ),
        ).thenAnswer(
          (_) => Stream.fromIterable(const [
            AssistantToolCallEvent(toolName: 'list-devices'),
            AssistantToolResultEvent(toolName: 'list-devices'),
            AssistantTextDelta('**Ringkasan**: Semua 3 node online.'),
            AssistantFinishEvent(),
          ]),
        );

        await tester.pumpWidget(
          Provider<AssistantRepository>.value(
            value: repo,
            child: const MaterialApp(home: AssistantScreen()),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Analis Cerdas Fire Free Forest'), findsOneWidget);
        expect(find.text('Ringkas status node'), findsOneWidget);

        await tester.tap(find.text('Ringkas status node'));
        await tester.pumpAndSettle();

        expect(find.textContaining('Semua 3 node online.'), findsOneWidget);
      },
    );

    testWidgets(
      'AssistantScreen timeout skips generate fallback, retry does not duplicate prompt, and threads sheet refreshes',
      (tester) async {
        final repo = _MockAssistantRepo();
        when(() => repo.getAgent()).thenAnswer(
          (_) async => const AssistantAgent(
            id: 'fff-data-analyst',
            name: 'Fire Free Forest Data Analyst',
            description: 'Analis telemetri hutan',
          ),
        );
        when(() => repo.listThreads()).thenAnswer(
          (_) async => const [
            AssistantThread(id: 'th-1', title: 'Riwayat Awal'),
          ],
        );
        when(() => repo.listMessages('th-1')).thenAnswer((_) async => const []);
        when(
          () => repo.createThread(
            threadId: any(named: 'threadId'),
            title: any(named: 'title'),
          ),
        ).thenAnswer(
          (_) async => const AssistantThread(id: 'th-new', title: 'Ringkasan'),
        );

        var streamAttempt = 0;
        when(
          () => repo.streamReply(
            prompt: any(named: 'prompt'),
            threadId: any(named: 'threadId'),
            agentId: any(named: 'agentId'),
          ),
        ).thenAnswer((_) {
          streamAttempt++;
          if (streamAttempt == 1) {
            return Stream<AssistantStreamEvent>.error(
              TimeoutException('Stream idle'),
            );
          }
          return Stream.fromIterable(const [
            AssistantTextDelta('Pemulihan berhasil.'),
            AssistantFinishEvent(),
          ]);
        });

        await tester.pumpWidget(
          Provider<AssistantRepository>.value(
            value: repo,
            child: const MaterialApp(home: AssistantScreen()),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Ringkas status node'));
        await tester.pumpAndSettle();

        // TimeoutException must NOT fall back to generateReply
        verifyNever(
          () => repo.generateReply(
            prompt: any(named: 'prompt'),
            threadId: any(named: 'threadId'),
            agentId: any(named: 'agentId'),
          ),
        );
        expect(find.text('Coba lagi'), findsOneWidget);
        expect(
          find.textContaining('Ringkas kondisi seluruh node saat ini'),
          findsOneWidget,
        );

        // Retry should remove the failed bubble pair and only show 1 user prompt
        await tester.tap(find.text('Coba lagi'));
        await tester.pumpAndSettle();

        expect(find.text('Pemulihan berhasil.'), findsOneWidget);
        expect(
          find.textContaining('Ringkas kondisi seluruh node saat ini'),
          findsOneWidget,
        );

        // Open threads drawer and tap refresh button
        await tester.tap(find.byTooltip('Riwayat percakapan'));
        await tester.pumpAndSettle();
        expect(find.text('Riwayat Awal'), findsNWidgets(2));

        await tester.tap(find.byTooltip('Muat ulang riwayat'));
        await tester.pumpAndSettle();

        verify(() => repo.listThreads()).called(greaterThanOrEqualTo(2));
      },
    );

    testWidgets(
      'AssistantScreen shows dedicated bootstrap error and recovers on retry',
      (tester) async {
        final repo = _MockAssistantRepo();
        var attempts = 0;
        when(() => repo.getAgent()).thenAnswer((_) async {
          attempts++;
          if (attempts == 1) {
            throw const ApiException(
              'Server sedang sibuk.',
              statusCode: 500,
              code: 'server_error',
            );
          }
          return const AssistantAgent(
            id: 'fff-data-analyst',
            name: 'Fire Free Forest Data Analyst',
            description: 'Analis telemetri hutan',
          );
        });
        when(() => repo.listThreads()).thenAnswer((_) async => const []);

        await tester.pumpWidget(
          Provider<AssistantRepository>.value(
            value: repo,
            child: const MaterialApp(home: AssistantScreen()),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Gagal memuat Asisten AI'), findsOneWidget);
        expect(find.text('Server sedang sibuk.'), findsOneWidget);
        expect(find.text('Analis Cerdas Fire Free Forest'), findsNothing);

        await tester.tap(find.text('Coba lagi'));
        await tester.pumpAndSettle();

        expect(find.text('Analis Cerdas Fire Free Forest'), findsOneWidget);
      },
    );

    testWidgets(
      'AssistantScreen preserves draft on starter tap, hides retry during 429 cooldown, re-triggers same prompt with new requestId, and renames thread safely',
      (tester) async {
        final repo = _MockAssistantRepo();
        when(() => repo.getAgent()).thenAnswer(
          (_) async => const AssistantAgent(
            id: 'fff-data-analyst',
            name: 'Fire Free Forest Data Analyst',
            description: 'Analis telemetri hutan',
          ),
        );
        when(() => repo.listThreads()).thenAnswer(
          (_) async => const [
            AssistantThread(id: 'th-1', title: 'Riwayat Awal'),
          ],
        );
        when(() => repo.listMessages('th-1')).thenAnswer((_) async => const []);
        when(
          () => repo.createThread(
            threadId: any(named: 'threadId'),
            title: any(named: 'title'),
          ),
        ).thenAnswer(
          (_) async => const AssistantThread(id: 'th-new', title: 'Sesi Baru'),
        );
        when(() => repo.renameThread('th-1', 'Judul Baru')).thenAnswer(
          (_) async => const AssistantThread(id: 'th-1', title: 'Judul Baru'),
        );

        var streamCalls = 0;
        when(
          () => repo.streamReply(
            prompt: any(named: 'prompt'),
            threadId: any(named: 'threadId'),
            agentId: any(named: 'agentId'),
          ),
        ).thenAnswer((_) {
          streamCalls++;
          if (streamCalls == 1) {
            return Stream<AssistantStreamEvent>.error(
              const ApiException(
                'Terlalu cepat.',
                statusCode: 429,
                code: 'rate_limited',
                retryAfterSeconds: 2,
              ),
            );
          }
          return Stream.fromIterable(const [
            AssistantTextDelta('Respon ke-2 OK.'),
            AssistantFinishEvent(),
          ]);
        });

        await tester.pumpWidget(
          Provider<AssistantRepository>.value(
            value: repo,
            child: const MaterialApp(
              home: AssistantScreen(
                initialPrompt: null,
                promptRequestId: null,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // User types a draft, then taps a starter prompt -> draft stays intact, 429 triggers cooldown
        await tester.enterText(find.byType(TextField), 'Draf penting saya');
        await tester.tap(find.text('Ringkas status node'));
        await tester.pump();

        expect(find.text('Draf penting saya'), findsOneWidget);
        expect(find.textContaining('Batas permintaan tercapai'), findsOneWidget);
        // Retry must NOT be active while cooldown > 0
        expect(find.text('Coba lagi'), findsNothing);

        // Let cooldown finish (2s + buffer)
        await tester.pump(const Duration(seconds: 3));
        expect(find.text('Coba lagi'), findsOneWidget);

        // Re-trigger same prompt text with different promptRequestId
        await tester.pumpWidget(
          Provider<AssistantRepository>.value(
            value: repo,
            child: const MaterialApp(
              home: AssistantScreen(
                initialPrompt: 'Cek node FFF-01',
                promptRequestId: 'req-1',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Respon ke-2 OK.'), findsOneWidget);

        await tester.pumpWidget(
          Provider<AssistantRepository>.value(
            value: repo,
            child: const MaterialApp(
              home: AssistantScreen(
                initialPrompt: 'Cek node FFF-01',
                promptRequestId: 'req-2',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(streamCalls, 3);

        // Rename thread via dialog without TextEditingController disposal crash
        await tester.tap(find.byTooltip('Riwayat percakapan'));
        await tester.pumpAndSettle();
        await tester.tap(find.byType(PopupMenuButton<String>).first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Ubah judul'));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.byType(TextField),
          ),
          'Judul Baru',
        );
        await tester.tap(find.text('Simpan'));
        await tester.pumpAndSettle();

        verify(() => repo.renameThread('th-1', 'Judul Baru')).called(1);
        await tester.tap(find.byTooltip('Riwayat percakapan'));
        await tester.pumpAndSettle();
        expect(find.text('Judul Baru'), findsOneWidget);
      },
    );

    testWidgets(
      'AnalyticsScreen recent event row is tappable and opens EventDetailSheet',
      (tester) async {
        final dashboardRepo = _MockDashboardRepo();
        final deviceRepo = _MockDeviceRepo();
        final eventRepo = _MockEventRepo();

        final event = Event.fromJson({
          'id': 'ev-analytics-1',
          'device_id': 'uuid-1',
          'event_type': 'LOW_BATTERY',
          'severity': 'WARNING',
          'status': 'OPEN',
          'message': 'Baterai rendah 14%.',
          'created_at': '2026-11-30T08:00:00Z',
          'metadata': {
            'metadata_source': 'command',
            'battery_percentage': 14,
            'command_id': 'CMD-ANA-1',
          },
          'device': {
            'id': 'uuid-1',
            'device_id': 'FFF-01',
            'name': 'Pos Sebangau',
            'location_name': 'Sebangau',
            'status': 'online',
          },
        });

        when(() => dashboardRepo.getSummary()).thenAnswer(
          (_) async => DashboardSummary(
            totalDevices: 1,
            onlineDevices: 1,
            offlineDevices: 0,
            activeEvents: 1,
            activeEventsBySeverity: const {'warning': 1},
            recentEvents: [event],
            riskCounts: const {'waspada': 1},
          ),
        );
        when(() => deviceRepo.listStatuses()).thenAnswer(
          (_) async => [
            DeviceStatus(
              device: Device(
                id: 'uuid-1',
                deviceId: 'FFF-01',
                name: 'Pos Sebangau',
                locationName: 'Sebangau',
                status: DeviceConnection.online,
                firmwareVersion: '1.2.3',
              ),
              connection: DeviceConnection.online,
              riskLevel: RiskLevel.waspada,
            ),
          ],
        );
        when(() => eventRepo.getEvent('ev-analytics-1'))
            .thenAnswer((_) async => event);
        when(() => eventRepo.listTimeline('ev-analytics-1')).thenAnswer(
          (_) async => const Paginated<EventTimeline>(
            items: [],
            page: 1,
            perPage: 20,
            total: 0,
          ),
        );

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider<AuthController>.value(
                value: _FakeAuthController(),
              ),
              Provider<DashboardRepository>.value(value: dashboardRepo),
              Provider<DeviceRepository>.value(value: deviceRepo),
              Provider<EventRepository>.value(value: eventRepo),
              Provider<RealtimeService>.value(value: _FakeRealtimeService()),
            ],
            child: const MaterialApp(home: AnalyticsScreen()),
          ),
        );
        await tester.pumpAndSettle();

        await tester.scrollUntilVisible(
          find.text('Baterai perangkat lemah'),
          250,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.text('Baterai perangkat lemah'));
        await tester.pumpAndSettle();

        expect(find.text('Snapshot Telemetri'), findsOneWidget);
        expect(find.text('CMD-ANA-1'), findsOneWidget);
      },
    );

    testWidgets(
      'SettingsScreen hides all server backend configuration UI',
      (tester) async {
        final settingsStore = AppSettingsStore();
        final themeController = ThemeController(settingsStore: settingsStore);

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider<AuthController>.value(
                value: _FakeAuthController(),
              ),
              ChangeNotifierProvider<ThemeController>.value(
                value: themeController,
              ),
            ],
            child: const MaterialApp(home: SettingsScreen()),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Pengaturan'), findsOneWidget);
        expect(find.text('TAMPILAN'), findsOneWidget);
        expect(find.text('Tema'), findsOneWidget);
        expect(find.text('Server backend'), findsNothing);
        expect(find.text('Kunci ke server default'), findsNothing);
        expect(find.text('Preset server'), findsNothing);
      },
    );

    testWidgets(
      'EventDetailSheet opened from both Riwayat and Analitik in StatefulShellRoute dismisses cleanly via X button and system back',
      (tester) async {
        final auth = _FakeAuthController();
        final dashboardRepo = _MockDashboardRepo();
        final deviceRepo = _MockDeviceRepo();
        final eventRepo = _MockEventRepo();
        final commandRepo = _MockCommandRepo();

        final event = Event.fromJson({
          'id': 'ev-shell-1',
          'device_id': 'uuid-1',
          'event_type': 'FIRE_DETECTED',
          'severity': 'CRITICAL',
          'status': 'OPEN',
          'message': 'Api terdeteksi di Pos Sebangau.',
          'created_at': '2026-11-30T08:00:00Z',
          'device': {
            'id': 'uuid-1',
            'device_id': 'FFF-01',
            'name': 'Pos Sebangau',
            'location_name': 'Sebangau',
            'status': 'online',
          },
        });

        final status = DeviceStatus(
          device: Device(
            id: 'uuid-1',
            deviceId: 'FFF-01',
            name: 'Pos Sebangau',
            locationName: 'Sebangau',
            status: DeviceConnection.online,
            firmwareVersion: '1.2.3',
            latitude: -2.31,
            longitude: 113.92,
          ),
          connection: DeviceConnection.online,
          riskLevel: RiskLevel.darurat,
        );

        when(() => deviceRepo.listStatuses()).thenAnswer((_) async => [status]);
        when(() => deviceRepo.listAllDevices()).thenAnswer(
          (_) async => [status.device],
        );
        when(() => deviceRepo.listDevices()).thenAnswer(
          (_) async => Paginated<Device>(
            items: [status.device],
            page: 1,
            perPage: 20,
            total: 1,
          ),
        );
        when(() => dashboardRepo.getSummary()).thenAnswer(
          (_) async => DashboardSummary(
            totalDevices: 1,
            onlineDevices: 1,
            offlineDevices: 0,
            activeEvents: 1,
            activeEventsBySeverity: const {'critical': 1},
            recentEvents: [event],
            riskCounts: const {'darurat': 1},
          ),
        );
        when(
          () => eventRepo.listEvents(
            severity: any(named: 'severity'),
            status: any(named: 'status'),
            eventType: any(named: 'eventType'),
            deviceId: any(named: 'deviceId'),
            from: any(named: 'from'),
            to: any(named: 'to'),
            page: any(named: 'page'),
            perPage: any(named: 'perPage'),
          ),
        ).thenAnswer(
          (_) async => Paginated<Event>(
            items: [event],
            page: 1,
            perPage: 20,
            total: 1,
          ),
        );
        when(() => eventRepo.getEvent('ev-shell-1'))
            .thenAnswer((_) async => event);
        when(
          () => eventRepo.listTimeline(
            'ev-shell-1',
            include: any(named: 'include'),
            page: any(named: 'page'),
            perPage: any(named: 'perPage'),
          ),
        ).thenAnswer(
          (_) async => const Paginated<EventTimeline>(
            items: [],
            page: 1,
            perPage: 20,
            total: 0,
          ),
        );

        final router = createRouter(auth);
        addTearDown(router.dispose);

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider<AuthController>.value(value: auth),
              Provider<DashboardRepository>.value(value: dashboardRepo),
              Provider<DeviceRepository>.value(value: deviceRepo),
              Provider<EventRepository>.value(value: eventRepo),
              Provider<CommandRepository>.value(value: commandRepo),
              Provider<RealtimeService>.value(value: _FakeRealtimeService()),
            ],
            child: MaterialApp.router(routerConfig: router),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Open from Riwayat (/history) and close with X button + system back
        router.go('/history');
        await tester.pumpAndSettle();

        await tester.tap(find.text('Api terdeteksi').first);
        await tester.pumpAndSettle();
        expect(find.text('Detail Kejadian'), findsOneWidget);

        await tester.tap(find.byTooltip('Tutup detail kejadian'));
        await tester.pumpAndSettle();
        expect(find.text('Detail Kejadian'), findsNothing);
        expect(find.text('Riwayat'), findsWidgets);

        // Re-open from Riwayat and test Android system Back (popRoute)
        await tester.tap(find.text('Api terdeteksi').first);
        await tester.pumpAndSettle();
        expect(find.text('Detail Kejadian'), findsOneWidget);

        final handledHistoryBack = await router.routerDelegate.popRoute();
        await tester.pumpAndSettle();
        expect(handledHistoryBack, isTrue);
        expect(find.text('Detail Kejadian'), findsNothing);
        expect(find.text('Riwayat'), findsWidgets);

        // Re-open from Riwayat and test swipe-down drag dismissal
        await tester.tap(find.text('Api terdeteksi').first);
        await tester.pumpAndSettle();
        expect(find.text('Detail Kejadian'), findsOneWidget);
        await tester.fling(
          find.text('Detail Kejadian'),
          const Offset(0, 500),
          1200,
        );
        await tester.pumpAndSettle();
        expect(find.text('Detail Kejadian'), findsNothing);

        // 2. Open from Analitik (/analytics) and close with X button + system back
        router.go('/analytics');
        await tester.pumpAndSettle();

        await tester.scrollUntilVisible(
          find.text('Api terdeteksi').first,
          250,
          scrollable: find.byType(Scrollable).last,
        );
        await tester.drag(
          find.byType(Scrollable).last,
          const Offset(0, -160),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Api terdeteksi').first);
        await tester.pumpAndSettle();
        expect(find.text('Detail Kejadian'), findsOneWidget);

        await tester.tap(find.byTooltip('Tutup detail kejadian'));
        await tester.pumpAndSettle();
        expect(find.text('Detail Kejadian'), findsNothing);
        expect(find.text('Analitik'), findsWidgets);

        await tester.tap(find.text('Api terdeteksi').first);
        await tester.pumpAndSettle();
        expect(find.text('Detail Kejadian'), findsOneWidget);

        final handledAnalyticsBack = await router.routerDelegate.popRoute();
        await tester.pumpAndSettle();
        expect(handledAnalyticsBack, isTrue);
        expect(find.text('Detail Kejadian'), findsNothing);
        expect(find.text('Analitik'), findsWidgets);
      },
    );

    testWidgets(
      'StatusScreen auto-zooms camera on initialization for multi-node, single-node, and falls back safely when empty',
      (tester) async {
        Future<FlutterMap> pumpMapWithStatuses(
          List<DeviceStatus> list,
          String caseKey,
        ) async {
          final deviceRepo = _MockDeviceRepo();
          final commandRepo = _MockCommandRepo();
          when(() => deviceRepo.listStatuses()).thenAnswer((_) async => list);

          await tester.pumpWidget(
            MultiProvider(
              key: ValueKey(caseKey),
              providers: [
                ChangeNotifierProvider<AuthController>.value(
                  value: _FakeAuthController(),
                ),
                Provider<DeviceRepository>.value(value: deviceRepo),
                Provider<CommandRepository>.value(value: commandRepo),
                Provider<RealtimeService>.value(value: _FakeRealtimeService()),
              ],
              child: MaterialApp(home: StatusScreen(key: ValueKey(caseKey))),
            ),
          );
          await tester.pumpAndSettle();
          return tester.widget<FlutterMap>(find.byType(FlutterMap));
        }

        // Case A: Multiple located nodes -> fits bounds closer than default zoom 4.5
        final multiMap = await pumpMapWithStatuses([
          DeviceStatus(
            device: Device(
              id: 'u1',
              deviceId: 'FFF-01',
              name: 'Pos Sebangau',
              locationName: 'Sebangau',
              status: DeviceConnection.online,
              latitude: -2.31,
              longitude: 113.92,
              firmwareVersion: '1.2.3',
            ),
            connection: DeviceConnection.online,
            riskLevel: RiskLevel.bahaya,
          ),
          DeviceStatus(
            device: Device(
              id: 'u2',
              deviceId: 'FFF-02',
              name: 'Pos Katingan',
              locationName: 'Katingan',
              status: DeviceConnection.online,
              latitude: -1.90,
              longitude: 113.40,
              firmwareVersion: '1.2.3',
            ),
            connection: DeviceConnection.online,
            riskLevel: RiskLevel.normal,
          ),
        ], 'multi');
        final multiCam = multiMap.mapController!.camera;
        expect(multiCam.zoom, greaterThan(6.0));
        expect(multiCam.center.latitude, inInclusiveRange(-2.6, -1.6));
        expect(multiCam.center.longitude, inInclusiveRange(113.2, 114.1));

        // Case B: Single located node -> centers on node with detail zoom (~12.0)
        final singleMap = await pumpMapWithStatuses([
          DeviceStatus(
            device: Device(
              id: 'u1',
              deviceId: 'FFF-01',
              name: 'Pos Sebangau',
              locationName: 'Sebangau',
              status: DeviceConnection.online,
              latitude: -2.31,
              longitude: 113.92,
              firmwareVersion: '1.2.3',
            ),
            connection: DeviceConnection.online,
            riskLevel: RiskLevel.normal,
          ),
        ], 'single');
        final singleCam = singleMap.mapController!.camera;
        expect(singleCam.zoom, greaterThanOrEqualTo(11.5));
        expect(singleCam.center.latitude, closeTo(-2.31, 0.05));
        expect(singleCam.center.longitude, closeTo(113.92, 0.05));

        // Case C: No located nodes -> safe default fallback
        final emptyMap = await pumpMapWithStatuses(const [], 'empty');
        final emptyCam = emptyMap.mapController!.camera;
        expect(emptyCam.zoom, closeTo(4.5, 0.01));
        expect(emptyCam.center.latitude, closeTo(-2.5, 0.01));
        expect(emptyCam.center.longitude, closeTo(118.0, 0.01));
      },
    );
  });
}
