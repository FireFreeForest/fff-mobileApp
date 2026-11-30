import 'dart:async';
import 'dart:convert';

import 'package:firefreeforest/core/network/api_client.dart';
import 'package:firefreeforest/core/network/api_exception.dart';
import 'package:firefreeforest/core/storage/app_settings_store.dart';
import 'package:firefreeforest/core/storage/secure_token_store.dart';
import 'package:firefreeforest/core/theme/app_theme.dart';
import 'package:firefreeforest/data/assistant_repository.dart';
import 'package:firefreeforest/data/command_repository.dart';
import 'package:firefreeforest/data/device_repository.dart';
import 'package:firefreeforest/data/event_repository.dart';
import 'package:firefreeforest/features/assistant/assistant_screen.dart';
import 'package:firefreeforest/features/auth/login_screen.dart';
import 'package:firefreeforest/features/history/event_detail_sheet.dart';
import 'package:firefreeforest/features/nodes/node_detail_screen.dart';
import 'package:firefreeforest/features/shell/app_shell.dart';
import 'package:firefreeforest/features/status/status_screen.dart';
import 'package:firefreeforest/models/assistant.dart';
import 'package:firefreeforest/models/command.dart';
import 'package:firefreeforest/models/device.dart';
import 'package:firefreeforest/models/device_status.dart';
import 'package:firefreeforest/models/event.dart';
import 'package:firefreeforest/models/paginated.dart';
import 'package:firefreeforest/models/realtime_event.dart';
import 'package:firefreeforest/models/telemetry.dart';
import 'package:firefreeforest/models/token_pair.dart';
import 'package:firefreeforest/models/user.dart';
import 'package:firefreeforest/services/realtime_service.dart';
import 'package:firefreeforest/services/realtime_updater.dart';
import 'package:firefreeforest/shared/widgets/server_settings_dialog.dart';
import 'package:firefreeforest/state/auth_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mocktail/mocktail.dart';
import 'package:provider/provider.dart';

class _MockTokenStore extends Mock implements SecureTokenStore {}

class _MockDeviceRepo extends Mock implements DeviceRepository {}

class _MockCommandRepo extends Mock implements CommandRepository {}

class _MockEventRepo extends Mock implements EventRepository {}

class _MockAssistantRepo extends Mock implements AssistantRepository {}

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

  void emit(RealtimeEvent event) => _events.add(event);

  @override
  void dispose() {
    unawaited(_events.close());
  }
}

class _FakeAuthController extends ChangeNotifier implements AuthController {
  @override
  AuthStatus get status => AuthStatus.authenticated;

  @override
  User? get user => const User(
    id: 'user-1',
    name: 'Petugas Lapangan',
    email: 'petugas@firefreeforest.web.id',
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
  bool get canOperate => true;

  @override
  bool get canResolve => true;

  @override
  bool get canManageDevices => true;

  @override
  Future<void> bootstrap() async {}

  @override
  void clearError() {}

  @override
  void handleSessionExpired() {}

  @override
  Future<bool> login({required String email, required String password}) async =>
      true;

  @override
  Future<void> logout() async {}

  @override
  Future<void> resetSessionForServerChange() async {}
}

class _FragmentedStreamClient extends http.BaseClient {
  _FragmentedStreamClient({required this.handler});

  final Future<http.StreamedResponse> Function(http.BaseRequest request) handler;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      handler(request);
}

void main() {
  setUpAll(() {
    registerFallbackValue(
      const TokenPair(accessToken: 'a', refreshToken: 'r'),
    );
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  group('Network & stream stress tests', () {
    test(
      'AssistantRepository reconstructs UTF-8 text and tool calls across 3-byte fragmented chunks',
      () async {
        final tokenStore = _MockTokenStore();
        when(() => tokenStore.readAccessToken())
            .thenAnswer((_) async => 'jwt-valid');

        const rs = '\x1E';
        final fullPayload = [
          'data: ${jsonEncode({'type': 'tool-call', 'payload': {'toolName': 'get-devices'}})}\n\n',
          '${jsonEncode({'type': 'tool-result', 'payload': {'toolName': 'get-devices'}})}$rs',
          'data: ${jsonEncode({'type': 'text-delta', 'payload': {'text': '🔥 Status: '}})}\n\n',
          'data: ${jsonEncode({'type': 'text-delta', 'payload': {'text': 'Semua node aman & baterai 85%.'}})}\n\n',
          'data: ${jsonEncode({'type': 'finish'})}\n\n',
          'data: [DONE]\n\n',
        ].join('');

        final rawBytes = utf8.encode(fullPayload);
        final client = _FragmentedStreamClient(
          handler: (request) async {
            expect(request.headers['Authorization'], 'Bearer jwt-valid');
            final controller = StreamController<List<int>>();
            unawaited(() async {
              for (var i = 0; i < rawBytes.length; i += 3) {
                final end = (i + 3 > rawBytes.length) ? rawBytes.length : i + 3;
                controller.add(rawBytes.sublist(i, end));
                await Future<void>.delayed(Duration.zero);
              }
              await controller.close();
            }());
            return http.StreamedResponse(
              controller.stream,
              200,
              headers: {'content-type': 'text/event-stream; charset=utf-8'},
            );
          },
        );

        final apiClient = ApiClient(
          baseUrl: 'https://api.firefreeforest.web.id',
          tokenStore: tokenStore,
          httpClient: client,
        );
        final repo = AssistantRepository(apiClient: apiClient);

        final events = await repo
            .streamReply(prompt: 'Ringkas status', threadId: 'thr-stress')
            .toList();

        final text = events
            .whereType<AssistantTextDelta>()
            .map((e) => e.text)
            .join();
        expect(text, '🔥 Status: Semua node aman & baterai 85%.');
        expect(events.whereType<AssistantToolCallEvent>(), hasLength(1));
        expect(events.whereType<AssistantToolResultEvent>(), hasLength(1));
        expect(events.whereType<AssistantFinishEvent>(), hasLength(1));
      },
    );

    test(
      'AssistantRepository transparently refreshes expired JWT on 401 and retries stream',
      () async {
        final tokenStore = _MockTokenStore();
        var currentAccess = 'expired-jwt';
        when(() => tokenStore.readAccessToken())
            .thenAnswer((_) async => currentAccess);
        when(() => tokenStore.readRefreshToken())
            .thenAnswer((_) async => 'refresh-jwt');
        when(() => tokenStore.saveTokens(any())).thenAnswer((inv) async {
          currentAccess = 'fresh-jwt';
        });

        var streamAttempts = 0;
        final client = _FragmentedStreamClient(
          handler: (request) async {
            if (request.url.path == '/api/v1/auth/refresh') {
              return http.StreamedResponse(
                Stream.value(
                  utf8.encode(
                    jsonEncode({
                      'data': {
                        'access_token': 'fresh-jwt',
                        'refresh_token': 'refresh-jwt-2',
                        'expires_in': 900,
                      },
                    }),
                  ),
                ),
                200,
              );
            }

            streamAttempts++;
            if (streamAttempts == 1) {
              expect(request.headers['Authorization'], 'Bearer expired-jwt');
              return http.StreamedResponse(
                Stream.value(
                  utf8.encode('{"error":{"code":"unauthorized"}}'),
                ),
                401,
              );
            }

            expect(request.headers['Authorization'], 'Bearer fresh-jwt');
            return http.StreamedResponse(
              Stream.value(
                utf8.encode(
                  'data: ${jsonEncode({'type': 'text-delta', 'payload': {'text': 'Pulih setelah refresh'}})}\n\ndata: [DONE]\n\n',
                ),
              ),
              200,
              headers: {'content-type': 'text/event-stream'},
            );
          },
        );

        final apiClient = ApiClient(
          baseUrl: 'https://api.firefreeforest.web.id',
          tokenStore: tokenStore,
          httpClient: client,
        );
        final repo = AssistantRepository(apiClient: apiClient);

        final events = await repo
            .streamReply(prompt: 'Cek', threadId: 'thr-refresh')
            .toList();

        expect(streamAttempts, 2);
        expect(
          events.whereType<AssistantTextDelta>().map((e) => e.text).join(),
          'Pulih setelah refresh',
        );
      },
    );

    test(
      'applyRealtimeToStatus stays consistent across 50 out-of-order burst events',
      () {
        final t10 = DateTime.utc(2026, 11, 30, 10, 0, 10);
        final t20 = DateTime.utc(2026, 11, 30, 10, 0, 20);
        final t05 = DateTime.utc(2026, 11, 30, 10, 0, 5);

        var status = DeviceStatus(
          device: const Device(
            id: 'u1',
            deviceId: 'FFF-01',
            name: 'Node 1',
            locationName: 'Sebangau',
            status: DeviceConnection.offline,
            firmwareVersion: '1.0.0',
          ),
          connection: DeviceConnection.offline,
          riskLevel: RiskLevel.normal,
          lastSeenAt: t10,
        );

        for (var i = 0; i < 50; i++) {
          final ts = i.isEven ? t20 : t05;
          status = applyRealtimeToStatus(
            status,
            RealtimeEvent(
              type: RealtimeTypes.telemetryDevice,
              deviceId: 'FFF-01',
              data: {
                'telemetry': {
                  'id': 'td-$i',
                  'device_id': 'u1',
                  'firmware_version': '1.2.$i',
                  'wifi_rssi': -60 - (i % 15),
                  'battery_voltage': 3.7,
                  'battery_percentage': 50 + (i % 40),
                  'recorded_at': ts.toIso8601String(),
                  'received_at': ts.toIso8601String(),
                },
              },
              timestamp: ts,
            ),
          );
        }

        expect(status.connection, DeviceConnection.online);
        expect(status.lastSeenAt, t20);
        // Out-of-order t05 packet (i=49) must NOT overwrite fresher t20 packet (i=48)
        expect(status.device.firmwareVersion, '1.2.48');
        expect(status.deviceTelemetry?.batteryPercentage, 50 + (48 % 40));
      },
    );

    test(
      'applyRealtimeToStatus ignores stale environment and fire packets',
      () {
        final t20 = DateTime.utc(2026, 11, 30, 10, 0, 20);
        final t05 = DateTime.utc(2026, 11, 30, 10, 0, 5);

        var status = DeviceStatus(
          device: const Device(
            id: 'u1',
            deviceId: 'FFF-01',
            name: 'Node 1',
            locationName: 'Sebangau',
            status: DeviceConnection.online,
            firmwareVersion: '1.0.0',
          ),
          connection: DeviceConnection.online,
          riskLevel: RiskLevel.normal,
          lastSeenAt: t20,
          environment: TelemetryEnvironment(
            id: 2,
            deviceId: 'u1',
            temperature: 33.5,
            humidity: 60.0,
            soilMoisture: 400,
            receivedAt: t20,
          ),
          fire: TelemetryFire(
            id: 2,
            deviceId: 'u1',
            smokeLevel: 220,
            flameDetected: false,
            pump: true,
            buzzer: false,
            receivedAt: t20,
          ),
        );

        status = applyRealtimeToStatus(
          status,
          RealtimeEvent(
            type: RealtimeTypes.telemetryEnvironment,
            deviceId: 'FFF-01',
            data: {
              'telemetry': {
                'id': 1,
                'device_id': 'u1',
                'temperature': 21.0,
                'humidity': 85.0,
                'soil_moisture': 700,
                'received_at': t05.toIso8601String(),
              },
            },
            timestamp: t05,
          ),
        );
        status = applyRealtimeToStatus(
          status,
          RealtimeEvent(
            type: RealtimeTypes.telemetryFire,
            deviceId: 'FFF-01',
            data: {
              'telemetry': {
                'id': 1,
                'device_id': 'u1',
                'smoke_level': 10,
                'flame_detected': false,
                'pump': false,
                'buzzer': false,
                'received_at': t05.toIso8601String(),
              },
            },
            timestamp: t05,
          ),
        );

        expect(status.environment?.temperature, 33.5);
        expect(status.fire?.smokeLevel, 220);
        expect(status.fire?.pump, isTrue);
        expect(status.lastSeenAt, t20);
      },
    );

    test(
      'AssistantRepository handles malformed UTF-8 bytes without crashing stream',
      () async {
        final tokenStore = _MockTokenStore();
        when(() => tokenStore.readAccessToken())
            .thenAnswer((_) async => 'jwt-valid');

        final malformedStream = <int>[
          ...utf8.encode('data: {"type":"text-delta","payload":{"text":"Aman '),
          0xFF,
          0xFE,
          ...utf8.encode('"}}\n\ndata: [DONE]\n\n'),
        ];

        final client = _FragmentedStreamClient(
          handler: (_) async => http.StreamedResponse(
            Stream.value(malformedStream),
            200,
            headers: {'content-type': 'text/event-stream'},
          ),
        );

        final apiClient = ApiClient(
          baseUrl: 'https://api.firefreeforest.web.id',
          tokenStore: tokenStore,
          httpClient: client,
        );
        final repo = AssistantRepository(apiClient: apiClient);

        final events = await repo
            .streamReply(prompt: 'Tes UTF8', threadId: 'thr-utf8')
            .toList();
        expect(events.whereType<AssistantTextDelta>(), isNotEmpty);
        expect(events.whereType<AssistantFinishEvent>(), hasLength(1));
      },
    );
  });

  Future<void> pumpNarrow(
    WidgetTester tester,
    Widget child, {
    ThemeData? theme,
  }) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        theme: theme ?? AppTheme.light(),
        builder: (context, widget) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: const TextScaler.linear(1.25),
          ),
          child: widget!,
        ),
        home: child,
      ),
    );
  }

  group('Narrow screen (320x568 @ 1.25x textScale) layout stress tests', () {

    testWidgets('AppShell 5-tab bar renders without overflow on 320px @ 1.25x', (
      tester,
    ) async {
      await pumpNarrow(
        tester,
        const AppShell(
          location: '/assistant',
          child: Center(child: Text('Body')),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Asisten'), findsOneWidget);
      expect(find.text('Riwayat'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'AssistantScreen markdown, long tokens, tool steps & dark theme fit 320px',
      (tester) async {
        final repo = _MockAssistantRepo();
        const agent = AssistantAgent(
          id: 'fff-data-analyst',
          name: 'Analis Cerdas',
        );
        final thread = AssistantThread(
          id: 'thr-long',
          title:
              'Investigasi Node Sangat Panjang Sekali Namanya Untuk Menguji Ellipsis Header',
          updatedAt: DateTime.utc(2026, 11, 30, 8, 0),
        );
        final messages = [
          AssistantMessage(
            id: 'm1',
            role: AssistantRole.user,
            content: 'Tolong cek node FFF-01 dan link log lengkapnya.',
            createdAt: DateTime.utc(2026, 11, 30, 8, 0),
          ),
          AssistantMessage(
            id: 'm2',
            role: AssistantRole.assistant,
            createdAt: DateTime.utc(2026, 11, 30, 8, 1),
            toolSteps: const [
              AssistantToolStep(
                toolName: 'get-devices-and-telemetry',
                status: AssistantToolStatus.done,
              ),
            ],
            content: '''
# Ringkasan Lapangan
- **Node FFF-01**: Aman (`smoke=120`)
- URL Log: https://api.firefreeforest.web.id/api/v1/devices/11111111-2222-3333-4444-555555555555/telemetry/device

```json
{"battery_percentage": 88, "wifi_rssi": -61}
```
''',
          ),
        ];

        when(() => repo.getAgent()).thenAnswer((_) async => agent);
        when(() => repo.listThreads()).thenAnswer((_) async => [thread]);
        when(() => repo.listMessages('thr-long'))
            .thenAnswer((_) async => messages);

        await pumpNarrow(
          tester,
          Provider<AssistantRepository>.value(
            value: repo,
            child: const AssistantScreen(),
          ),
          theme: AppTheme.dark(),
        );
        await tester.pumpAndSettle();

        expect(find.textContaining('Ringkasan Lapangan'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'NodeDetailScreen quick actions & device health fit 320px @ 1.25x',
      (tester) async {
        final deviceRepo = _MockDeviceRepo();
        final commandRepo = _MockCommandRepo();
        final now = DateTime.utc(2026, 11, 30, 8, 0);
        final status = DeviceStatus(
          device: Device(
            id: 'u1',
            deviceId: 'FFF-01',
            name: 'Pos Pengamatan Utama Sebangau Utara',
            locationName: 'Zona Gambut Timur',
            status: DeviceConnection.online,
            firmwareVersion: '1.4.2',
            lastSeenAt: now,
          ),
          connection: DeviceConnection.online,
          riskLevel: RiskLevel.waspada,
          lastSeenAt: now,
          environment: TelemetryEnvironment(
            id: 1,
            deviceId: 'u1',
            temperature: 34.5,
            humidity: 60,
            soilMoisture: 450,
            recordedAt: now,
            receivedAt: now,
          ),
          fire: TelemetryFire(
            id: 1,
            deviceId: 'u1',
            smokeLevel: 420,
            flameDetected: false,
            pump: false,
            buzzer: false,
            recordedAt: now,
            receivedAt: now,
          ),
          deviceTelemetry: TelemetryDevice(
            id: 1,
            deviceId: 'u1',
            firmwareVersion: '1.4.2',
            wifiRssi: -78,
            batteryVoltage: 3.45,
            batteryPercentage: 17,
            recordedAt: now,
            receivedAt: now,
          ),
        );

        when(() => deviceRepo.getStatus('FFF-01'))
            .thenAnswer((_) async => status);
        when(() => deviceRepo.listFireHistory('FFF-01', perPage: 30))
            .thenAnswer((_) async => Paginated.empty());

        await pumpNarrow(
          tester,
          MultiProvider(
            providers: [
              ChangeNotifierProvider<AuthController>.value(
                value: _FakeAuthController(),
              ),
              Provider<DeviceRepository>.value(value: deviceRepo),
              Provider<CommandRepository>.value(value: commandRepo),
              Provider<RealtimeService>.value(value: _FakeRealtimeService()),
            ],
            child: const NodeDetailScreen(deviceId: 'FFF-01'),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('KESEHATAN PERANGKAT'), findsOneWidget);
        expect(find.text('17%'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'EventDetailSheet & ServerSettingsDialog fit 320px @ 1.25x without overflow',
      (tester) async {
        final eventRepo = _MockEventRepo();
        final event = Event(
          id: 'ev-narrow',
          deviceId: 'FFF-01',
          eventType: 'LOW_BATTERY',
          source: 'device_battery',
          severity: EventSeverity.warning,
          status: EventStatus.active,
          message: 'Baterai perangkat lemah (di bawah 20%).',
          createdAt: DateTime.utc(2026, 11, 30, 8, 0),
          metadata: {
            'metadata_source': 'command',
            'captured_at': '2026-11-30T08:00:00Z',
            'battery_percentage': 14,
            'battery_voltage': 3.39,
            'wifi_rssi': -72,
            'firmware_version': '1.4.2',
          },
        );
        when(() => eventRepo.getEvent('ev-narrow'))
            .thenAnswer((_) async => event);
        when(() => eventRepo.listTimeline('ev-narrow'))
            .thenAnswer((_) async => Paginated.empty());

        final apiClient = ApiClient(
          baseUrl: 'https://api.firefreeforest.web.id',
          tokenStore: _MockTokenStore(),
          httpClient: MockClient(
            (_) async => http.Response('{"status":"ok"}', 503),
          ),
        );

        await pumpNarrow(
          tester,
          MultiProvider(
            providers: [
              ChangeNotifierProvider<AuthController>.value(
                value: _FakeAuthController(),
              ),
              Provider<EventRepository>.value(value: eventRepo),
              Provider<ApiClient>.value(value: apiClient),
            ],
            child: Scaffold(
              body: EventDetailSheet(
                event: event,
                device: null,
                onUpdated: (_) {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Snapshot Telemetri'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await pumpNarrow(
          tester,
          Provider<ApiClient>.value(
            value: apiClient,
            child: const Scaffold(
              body: ServerSettingsDialog(
                currentUrl: 'https://api.firefreeforest.web.id',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Preset server'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'LoginScreen demo banner & expanded credentials fit 320px @ 1.25x without overflow',
      (tester) async {
        final apiClient = ApiClient(
          baseUrl: 'https://api.firefreeforest.web.id',
          tokenStore: _MockTokenStore(),
        );
        await pumpNarrow(
          tester,
          MultiProvider(
            providers: [
              ChangeNotifierProvider<AuthController>.value(
                value: _FakeAuthController(),
              ),
              Provider<ApiClient>.value(value: apiClient),
              Provider<RealtimeService>.value(value: _FakeRealtimeService()),
              Provider<AppSettingsStore>(create: (_) => AppSettingsStore()),
            ],
            child: const LoginScreen(),
          ),
          theme: AppTheme.dark(),
        );
        await tester.pumpAndSettle();

        expect(find.text('DEMO VERSION · OPEN'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.ensureVisible(find.text('Lihat kredensial'));
        await tester.tap(find.text('Lihat kredensial'));
        await tester.pumpAndSettle();
        expect(
          find.text('administrator@firefreeforest.web.id'),
          findsNWidgets(2),
        );
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('Concurrency & error resilience stress tests', () {
    testWidgets(
      'AssistantScreen cancels in-flight createThread race, hides composer on 500 bootstrap, and handles ClientException / empty finish',
      (tester) async {
        final repo = _MockAssistantRepo();
        var bootstrapAttempts = 0;
        when(() => repo.getAgent()).thenAnswer((_) async {
          bootstrapAttempts++;
          if (bootstrapAttempts == 1) {
            throw const ApiException(
              'Server down',
              statusCode: 500,
              code: 'server_error',
            );
          }
          return const AssistantAgent(
            id: 'fff-data-analyst',
            name: 'Analis Cerdas',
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

        // Composer must be hidden during bootstrap 500 error state
        expect(find.text('Gagal memuat Asisten AI'), findsOneWidget);
        expect(find.byType(TextField), findsNothing);

        // Recover via retry
        await tester.tap(find.text('Coba lagi'));
        await tester.pumpAndSettle();
        expect(find.byType(TextField), findsOneWidget);

        // 1) Cancellation race while createThread is pending
        final createCompleter = Completer<AssistantThread>();
        when(
          () => repo.createThread(
            threadId: any(named: 'threadId'),
            title: any(named: 'title'),
          ),
        ).thenAnswer((_) => createCompleter.future);

        await tester.tap(find.text('Ringkas status node'));
        await tester.pump();
        // Tap "Percakapan baru" BEFORE createThread resolves
        await tester.tap(find.byTooltip('Percakapan baru'));
        await tester.pump();

        createCompleter.complete(
          const AssistantThread(id: 'stale-thr', title: 'Stale'),
        );
        await tester.pumpAndSettle();

        // Must NOT have started streaming or selected the cancelled thread
        verifyNever(
          () => repo.streamReply(
            prompt: any(named: 'prompt'),
            threadId: 'stale-thr',
            agentId: any(named: 'agentId'),
          ),
        );
        expect(find.text('Percakapan baru'), findsWidgets);

        // 2) ClientException mid-stream drop + empty AssistantFinishEvent recovery
        when(
          () => repo.createThread(
            threadId: any(named: 'threadId'),
            title: any(named: 'title'),
          ),
        ).thenAnswer(
          (_) async => const AssistantThread(id: 'thr-live', title: 'Live'),
        );

        var streamCount = 0;
        when(
          () => repo.streamReply(
            prompt: any(named: 'prompt'),
            threadId: 'thr-live',
            agentId: any(named: 'agentId'),
          ),
        ).thenAnswer((_) {
          streamCount++;
          if (streamCount == 1) {
            return Stream<AssistantStreamEvent>.error(
              http.ClientException('Connection closed before full header'),
            );
          }
          return Stream.fromIterable(const [AssistantFinishEvent()]);
        });
        when(
          () => repo.generateReply(
            prompt: any(named: 'prompt'),
            threadId: any(named: 'threadId'),
            agentId: any(named: 'agentId'),
          ),
        ).thenThrow(http.ClientException('Connection reset'));

        await tester.enterText(find.byType(TextField), 'Uji koneksi');
        await tester.tap(find.byTooltip('Kirim pertanyaan'));
        await tester.pumpAndSettle();

        expect(
          find.text('Koneksi ke server terputus. Periksa jaringan lalu coba lagi.'),
          findsOneWidget,
        );

        // Retry gets empty AssistantFinishEvent -> clear error message, not blank
        await tester.tap(find.text('Coba lagi'));
        await tester.pumpAndSettle();
        expect(
          find.text('Asisten tidak mengembalikan jawaban.'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'NodeDetailScreen ignores stale concurrent _load response on realtime reconnect',
      (tester) async {
        final deviceRepo = _MockDeviceRepo();
        final commandRepo = _MockCommandRepo();
        final eventRepo = _MockEventRepo();
        final realtime = _FakeRealtimeService();
        final now = DateTime.utc(2026, 11, 30, 9, 0);

        final firstLoadCompleter = Completer<DeviceStatus>();
        var statusCalls = 0;
        when(() => deviceRepo.getStatus('FFF-01')).thenAnswer((_) {
          statusCalls++;
          if (statusCalls == 1) return firstLoadCompleter.future;
          return Future.value(
            DeviceStatus(
              device: Device(
                id: 'u1',
                deviceId: 'FFF-01',
                name: 'Pos Sebangau BARU',
                locationName: 'Zona Baru',
                status: DeviceConnection.online,
                firmwareVersion: '1.2.0',
                lastSeenAt: now,
              ),
              connection: DeviceConnection.online,
              riskLevel: RiskLevel.normal,
              lastSeenAt: now,
            ),
          );
        });
        when(() => deviceRepo.getLatest('FFF-01')).thenThrow(Exception('skip'));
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
          () => eventRepo.listEvents(deviceId: 'FFF-01', perPage: 5),
        ).thenAnswer(
          (_) async => const Paginated<Event>(
            items: [],
            page: 1,
            perPage: 5,
            total: 0,
          ),
        );

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider<AuthController>.value(
                value: _FakeAuthController(),
              ),
              Provider<DeviceRepository>.value(value: deviceRepo),
              Provider<CommandRepository>.value(value: commandRepo),
              Provider<EventRepository>.value(value: eventRepo),
              Provider<RealtimeService>.value(value: realtime),
            ],
            child: const MaterialApp(home: NodeDetailScreen(deviceId: 'FFF-01')),
          ),
        );
        await tester.pump();

        // Trigger a second _load via realtime reconnect BEFORE the first slow _load completes
        realtime.emit(
          const RealtimeEvent(type: RealtimeTypes.reconnected, data: {}),
        );
        await tester.pumpAndSettle();
        expect(find.text('Pos Sebangau BARU'), findsOneWidget);

        // Now resolve the stale first _load with older name -> must be ignored!
        firstLoadCompleter.complete(
          DeviceStatus(
            device: Device(
              id: 'u1',
              deviceId: 'FFF-01',
              name: 'Pos Sebangau LAMA',
              locationName: 'Zona Lama',
              status: DeviceConnection.offline,
              firmwareVersion: '1.0.0',
              lastSeenAt: now,
            ),
            connection: DeviceConnection.offline,
            riskLevel: RiskLevel.bahaya,
            lastSeenAt: now,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Pos Sebangau BARU'), findsOneWidget);
        expect(find.text('Pos Sebangau LAMA'), findsNothing);
      },
    );

    testWidgets(
      'StatusScreen interactive map controls, search, legend, node carousel, and telemetry fit 320px @ 1.25x without overflow',
      (tester) async {
        final deviceRepo = _MockDeviceRepo();
        final commandRepo = _MockCommandRepo();
        final realtime = _FakeRealtimeService();
        final now = DateTime.now().toUtc();

        final statuses = [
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
              lastSeenAt: now,
            ),
            connection: DeviceConnection.online,
            riskLevel: RiskLevel.bahaya,
            lastSeenAt: now,
            environment: TelemetryEnvironment(
              id: 1,
              deviceId: 'u1',
              temperature: 37.5,
              humidity: 42,
              soilMoisture: 840,
              receivedAt: now,
            ),
            fire: TelemetryFire(
              id: 2,
              deviceId: 'u1',
              smokeLevel: 780,
              flameDetected: true,
              pump: true,
              buzzer: true,
              receivedAt: now,
            ),
            deviceTelemetry: TelemetryDevice(
              id: 3,
              deviceId: 'u1',
              firmwareVersion: '1.2.3',
              wifiRssi: -71,
              batteryVoltage: 3.45,
              batteryPercentage: 15,
              receivedAt: now,
            ),
          ),
          DeviceStatus(
            device: Device(
              id: 'u2',
              deviceId: 'FFF-02',
              name: 'Pos Katingan',
              locationName: 'Katingan',
              status: DeviceConnection.online,
              latitude: -1.9,
              longitude: 113.4,
              firmwareVersion: '1.2.3',
              lastSeenAt: now,
            ),
            connection: DeviceConnection.online,
            riskLevel: RiskLevel.normal,
            lastSeenAt: now,
          ),
          DeviceStatus(
            device: Device(
              id: 'u3',
              deviceId: 'FFF-03',
              name: 'Pos Tanpa GPS',
              locationName: 'Gudang',
              status: DeviceConnection.offline,
              firmwareVersion: '1.0.0',
              lastSeenAt: now,
            ),
            connection: DeviceConnection.offline,
            riskLevel: RiskLevel.unknown,
            lastSeenAt: now,
          ),
        ];

        when(() => deviceRepo.listStatuses()).thenAnswer((_) async => statuses);
        when(() => commandRepo.requestTelemetryRefresh(deviceId: 'FFF-01'))
            .thenAnswer(
              (_) async => const Command(
                id: 'cmd-1',
                commandId: 'CMD-MAP-1',
                deviceId: 'u1',
                action: 'GET_ALL_TELEMETRY',
                payload: {},
                status: CommandStatus.success,
                origin: 'manual',
              ),
            );

        await pumpNarrow(
          tester,
          MultiProvider(
            providers: [
              ChangeNotifierProvider<AuthController>.value(
                value: _FakeAuthController(),
              ),
              Provider<DeviceRepository>.value(value: deviceRepo),
              Provider<CommandRepository>.value(value: commandRepo),
              Provider<RealtimeService>.value(value: realtime),
            ],
            child: const StatusScreen(),
          ),
          theme: AppTheme.dark(),
        );
        await tester.pumpAndSettle();

        expect(find.text('3 node · 2 online'), findsOneWidget);
        expect(find.text('Tanpa GPS'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Toggle legend expand
        await tester.tap(find.text('Legenda'));
        await tester.pumpAndSettle();
        expect(find.text('Darurat'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Toggle inline search and filter down to FFF-02
        await tester.tap(find.byTooltip('Cari node'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), 'Katingan');
        await tester.pumpAndSettle();
        expect(find.text('1 node · 1 online'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Clear search back to all 3 nodes
        await tester.tap(find.byTooltip('Hapus pencarian'));
        await tester.pumpAndSettle();
        expect(find.text('3 node · 2 online'), findsOneWidget);

        // Exercise floating map controls
        await tester.tap(find.byTooltip('Perbesar peta'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Tampilkan atau sembunyikan label node'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Ubah mode warna peta'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Pusatkan peta'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Drag sheet up and select FFF-01 -> verify SelectedNodePanel with badges, carousel, & actions
        await tester.drag(
          find.text('3 node · 2 online'),
          const Offset(0, -240),
        );
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('FFF-01').last);
        await tester.tap(find.text('FFF-01').last);
        await tester.pumpAndSettle();

        expect(find.text('NODE TERPILIH'), findsOneWidget);
        expect(find.text('1/3'), findsOneWidget);
        expect(find.text('Api aktif'), findsOneWidget);
        expect(find.text('Pompa ON'), findsOneWidget);
        expect(find.text('Baterai lemah'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Trigger Tarik telemetri directly from map panel
        await tester.ensureVisible(find.text('Tarik telemetri'));
        await tester.tap(find.text('Tarik telemetri'));
        await tester.pumpAndSettle();
        verify(
          () => commandRepo.requestTelemetryRefresh(deviceId: 'FFF-01'),
        ).called(1);

        // Cycle to next node via carousel chevron, then back to FFF-01 and rapid close -> reselect (< 220ms)
        await tester.ensureVisible(find.byTooltip('Node berikutnya'));
        await tester.tap(find.byTooltip('Node berikutnya'));
        await tester.pumpAndSettle();
        expect(find.text('2/3'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.tap(find.byTooltip('Node sebelumnya'));
        await tester.pumpAndSettle();
        expect(find.text('1/3'), findsOneWidget);

        // Rapid close -> reselect same node within < 220ms AnimatedSwitcher transition
        await tester.tap(find.byTooltip('Tutup'));
        await tester.pump(const Duration(milliseconds: 80));
        final chipFinder = find
            .descendant(
              of: find.byType(DraggableScrollableSheet),
              matching: find.text('FFF-01'),
            )
            .first;
        await tester.ensureVisible(chipFinder);
        await tester.pump(const Duration(milliseconds: 20));
        await tester.tap(chipFinder);
        await tester.pump(const Duration(milliseconds: 50));
        expect(tester.takeException(), isNull);
        await tester.pumpAndSettle();

        expect(find.text('NODE TERPILIH'), findsOneWidget);
        expect(find.text('1/3'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
