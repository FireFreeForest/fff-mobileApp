import 'dart:async';
import 'dart:convert';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:firefreeforest/core/network/api_client.dart';
import 'package:firefreeforest/core/storage/app_settings_store.dart';
import 'package:firefreeforest/core/storage/secure_token_store.dart';
import 'package:firefreeforest/core/theme/theme_controller.dart';
import 'package:firefreeforest/data/push_repository.dart';
import 'package:firefreeforest/features/settings/settings_screen.dart';
import 'package:firefreeforest/models/user.dart';
import 'package:firefreeforest/services/fcm_service.dart';
import 'package:firefreeforest/services/local_notification_service.dart';
import 'package:firefreeforest/state/auth_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mocktail/mocktail.dart';
import 'package:provider/provider.dart';

class _MockTokenStore extends Mock implements SecureTokenStore {}

class _MockPushRepository extends Mock implements PushRepository {}

class _MockLocalNotificationsPlugin extends Mock
    implements FlutterLocalNotificationsPlugin {}

class _MockAndroidPlugin extends Mock
    implements AndroidFlutterLocalNotificationsPlugin {}

class _FakeAuthController extends ChangeNotifier implements AuthController {
  @override
  User? get user => User(
    id: 'u1',
    name: 'Administrator',
    email: 'administrator@firefreeforest.web.id',
    role: UserRole.admin,
    isActive: true,
    createdAt: DateTime.utc(2026, 1, 1),
  );

  @override
  bool get isLoading => false;

  @override
  AuthStatus get status => AuthStatus.authenticated;

  @override
  bool get isAuthenticated => true;

  @override
  bool get canOperate => true;

  @override
  bool get canResolve => false;

  @override
  bool get canManageDevices => true;

  @override
  String? get errorMessage => null;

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

class _FakeMessagingGateway implements MessagingGateway {
  final _onMessage = StreamController<RemoteMessage>.broadcast();
  final _onOpened = StreamController<RemoteMessage>.broadcast();
  final _onTokenRefresh = StreamController<String>.broadcast();

  RemoteMessage? initialMessage;
  String? token = 'fcm-token-1';
  AuthorizationStatus permissionStatus = AuthorizationStatus.authorized;
  int requestPermissionCalls = 0;

  @override
  Stream<RemoteMessage> get onMessage => _onMessage.stream;

  @override
  Stream<RemoteMessage> get onMessageOpenedApp => _onOpened.stream;

  @override
  Stream<String> get onTokenRefresh => _onTokenRefresh.stream;

  @override
  Future<RemoteMessage?> getInitialMessage() async => initialMessage;

  @override
  Future<String?> getToken() async => token;

  @override
  Future<NotificationSettings> requestPermission() async {
    requestPermissionCalls++;
    return NotificationSettings(
      alert: AppleNotificationSetting.enabled,
      announcement: AppleNotificationSetting.notSupported,
      authorizationStatus: permissionStatus,
      badge: AppleNotificationSetting.enabled,
      carPlay: AppleNotificationSetting.notSupported,
      criticalAlert: AppleNotificationSetting.notSupported,
      lockScreen: AppleNotificationSetting.enabled,
      notificationCenter: AppleNotificationSetting.enabled,
      providesAppNotificationSettings: AppleNotificationSetting.notSupported,
      showPreviews: AppleShowPreviewSetting.always,
      sound: AppleNotificationSetting.enabled,
      timeSensitive: AppleNotificationSetting.notSupported,
    );
  }

  @override
  Future<void> setForegroundNotificationPresentationOptions({
    bool alert = false,
    bool badge = false,
    bool sound = false,
  }) async {}

  void emitMessage(RemoteMessage message) => _onMessage.add(message);

  void emitOpened(RemoteMessage message) => _onOpened.add(message);

  void emitTokenRefresh(String newToken) => _onTokenRefresh.add(newToken);

  Future<void> close() async {
    await _onMessage.close();
    await _onOpened.close();
    await _onTokenRefresh.close();
  }
}

class _SpyLocalNotificationService extends LocalNotificationService {
  _SpyLocalNotificationService();

  final List<Map<String, dynamic>> shown = [];
  bool initialized = false;
  bool? notificationsEnabled = true;
  bool? requestedPermission = true;
  String? launchPayload;
  void Function(String? payload)? _onTap;

  @override
  Future<void> initialize({
    void Function(String? payload)? onNotificationTap,
  }) async {
    initialized = true;
    _onTap = onNotificationTap;
  }

  @override
  Future<bool?> areNotificationsEnabled() async => notificationsEnabled;

  @override
  Future<bool?> requestPermission() async => requestedPermission;

  @override
  Future<String?> getLaunchNotificationPayload() async => launchPayload;

  @override
  Future<void> show({
    required String title,
    required String body,
    String? eventType,
    String? payload,
    int? id,
  }) async {
    shown.add({
      'id': id,
      'title': title,
      'body': body,
      'eventType': eventType,
      'payload': payload,
    });
  }

  void simulateTap(String? payload) => _onTap?.call(payload);
}

void main() {
  setUpAll(() {
    registerFallbackValue(
      const InitializationSettings(
        android: AndroidInitializationSettings('@drawable/ic_stat_notification'),
      ),
    );
    registerFallbackValue(
      const AndroidNotificationChannel('id', 'name'),
    );
    registerFallbackValue(const NotificationDetails());
  });

  group('LocalNotificationService', () {
    test('creates all 3 max-importance channels and allocates unique IDs', () async {
      final plugin = _MockLocalNotificationsPlugin();
      final androidPlugin = _MockAndroidPlugin();

      when(
        () => plugin.initialize(
          settings: any(named: 'settings'),
          onDidReceiveNotificationResponse: any(
            named: 'onDidReceiveNotificationResponse',
          ),
        ),
      ).thenAnswer((_) async => true);
      when(
        () => plugin
            .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin
            >(),
      ).thenReturn(androidPlugin);
      when(
        () => androidPlugin.createNotificationChannel(any()),
      ).thenAnswer((_) async {});

      final shownIds = <int>[];
      when(
        () => plugin.show(
          id: any(named: 'id'),
          title: any(named: 'title'),
          body: any(named: 'body'),
          notificationDetails: any(named: 'notificationDetails'),
          payload: any(named: 'payload'),
        ),
      ).thenAnswer((invocation) async {
        shownIds.add(invocation.namedArguments[#id] as int);
      });

      final service = LocalNotificationService(plugin: plugin);
      await service.initialize();

      final createdChannels =
          verify(
            () => androidPlugin.createNotificationChannel(captureAny()),
          ).captured.cast<AndroidNotificationChannel>();
      expect(createdChannels.map((c) => c.id), [
        'fire_alerts_fire',
        'fire_alerts_warning',
        'fire_alerts_error',
      ]);
      for (final channel in createdChannels) {
        expect(channel.importance, Importance.max);
        expect(channel.playSound, isTrue);
      }

      await service.show(
        title: 'Api Terdeteksi',
        body: 'Node FFF-01 mendeteksi api',
        eventType: 'FIRE_DETECTED',
      );
      await service.show(
        title: 'Asap Terdeteksi',
        body: 'Node FFF-01 mendeteksi asap',
        eventType: 'SMOKE_DETECTED',
      );

      expect(shownIds, hasLength(2));
      expect(shownIds[0], isNot(equals(shownIds[1])));
      expect(shownIds.every((id) => id > 0), isTrue);
    });
  });

  group('FcmService', () {
    test('requests permission, loads token, and registers with backend', () async {
      final tokenStore = _MockTokenStore();
      final pushRepo = _MockPushRepository();
      final gateway = _FakeMessagingGateway();
      final local = _SpyLocalNotificationService();
      final apiClient = ApiClient(
        baseUrl: 'https://api.firefreeforest.web.id',
        tokenStore: tokenStore,
        httpClient: MockClient((_) async => http.Response('{}', 200)),
      );

      when(() => tokenStore.readAccessToken()).thenAnswer(
        (_) async => 'jwt-access-token',
      );
      when(() => pushRepo.registerToken(any())).thenAnswer((_) async {});

      final fcm = FcmService(
        apiClient: apiClient,
        pushRepository: pushRepo,
        tokenStore: tokenStore,
        localNotifications: local,
        messaging: gateway,
      );

      await fcm.initialize();
      expect(local.initialized, isTrue);
      expect(gateway.requestPermissionCalls, 0);

      await fcm.requestPermissionsAndRefresh();
      expect(gateway.requestPermissionCalls, 1);
      expect(fcm.status.isReady, isTrue);
      expect(fcm.status.fcmToken, 'fcm-token-1');
      verify(() => pushRepo.registerToken('fcm-token-1')).called(1);

      // Token refresh triggers forced re-registration.
      gateway.emitTokenRefresh('fcm-token-2');
      await Future<void>.delayed(Duration.zero);
      verify(() => pushRepo.registerToken('fcm-token-2')).called(1);

      fcm.dispose();
      await gateway.close();
    });

    test('retries token registration on app resume after transient failure', () async {
      final tokenStore = _MockTokenStore();
      final pushRepo = _MockPushRepository();
      final gateway = _FakeMessagingGateway();
      final local = _SpyLocalNotificationService();
      final apiClient = ApiClient(
        baseUrl: 'https://api.firefreeforest.web.id',
        tokenStore: tokenStore,
        httpClient: MockClient((_) async => http.Response('{}', 200)),
      );

      when(() => tokenStore.readAccessToken()).thenAnswer(
        (_) async => 'jwt-access-token',
      );
      var attempts = 0;
      when(() => pushRepo.registerToken(any())).thenAnswer((_) async {
        attempts++;
        if (attempts == 1) {
          throw Exception('network unavailable');
        }
      });

      final fcm = FcmService(
        apiClient: apiClient,
        pushRepository: pushRepo,
        tokenStore: tokenStore,
        localNotifications: local,
        messaging: gateway,
      );

      await fcm.initialize();
      await fcm.requestPermissionsAndRefresh();
      expect(fcm.status.tokenRegistered, isFalse);
      expect(fcm.status.lastError, contains('network unavailable'));

      await fcm.onAppResumed(isAuthenticated: true);
      expect(fcm.status.tokenRegistered, isTrue);
      expect(fcm.status.lastError, isNull);
      expect(attempts, 2);

      fcm.dispose();
      await gateway.close();
    });

    test('shows foreground pop-up for notification and data-only payloads and emits tap device_id', () async {
      final tokenStore = _MockTokenStore();
      final pushRepo = _MockPushRepository();
      final gateway = _FakeMessagingGateway()
        ..initialMessage = const RemoteMessage(
          data: {'device_id': 'FFF-INITIAL'},
        );
      final local = _SpyLocalNotificationService();
      final apiClient = ApiClient(
        baseUrl: 'https://api.firefreeforest.web.id',
        tokenStore: tokenStore,
        httpClient: MockClient((_) async => http.Response('{}', 200)),
      );

      final fcm = FcmService(
        apiClient: apiClient,
        pushRepository: pushRepo,
        tokenStore: tokenStore,
        localNotifications: local,
        messaging: gateway,
      );

      final tappedDevices = <String>[];
      final sub = fcm.deviceTaps.listen(tappedDevices.add);

      await fcm.initialize();
      expect(fcm.takePendingDeviceId(), 'FFF-INITIAL');

      gateway.emitMessage(
        const RemoteMessage(
          notification: RemoteNotification(
            title: 'Kebakaran Terdeteksi!',
            body: 'Node Sektor Utara mendeteksi api.',
          ),
          data: {
            'device_id': 'FFF-01',
            'event_type': 'FIRE_DETECTED',
          },
        ),
      );
      gateway.emitMessage(
        const RemoteMessage(
          data: {
            'device_id': 'FFF-02',
            'device_name': 'Sektor Timur',
            'event_type': 'SMOKE_DETECTED',
          },
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(local.shown, hasLength(2));
      expect(local.shown[0]['title'], 'Kebakaran Terdeteksi!');
      expect(local.shown[0]['eventType'], 'FIRE_DETECTED');
      expect(local.shown[1]['title'], 'Peringatan Fire Free Forest');
      expect(local.shown[1]['body'], 'Peringatan dari Sektor Timur');
      expect(local.shown[1]['eventType'], 'SMOKE_DETECTED');

      local.simulateTap(jsonEncode({'device_id': 'FFF-01'}));
      gateway.emitOpened(
        const RemoteMessage(data: {'device_id': 'FFF-02'}),
      );
      await Future<void>.delayed(Duration.zero);

      expect(tappedDevices, ['FFF-INITIAL', 'FFF-01', 'FFF-02']);

      await sub.cancel();
      fcm.dispose();
      await gateway.close();
    });

    test('reads cold-start local notification payload when getInitialMessage is null', () async {
      final tokenStore = _MockTokenStore();
      final pushRepo = _MockPushRepository();
      final gateway = _FakeMessagingGateway();
      final local = _SpyLocalNotificationService()
        ..launchPayload = jsonEncode({'device_id': 'FFF-COLD-LOCAL'});
      final apiClient = ApiClient(
        baseUrl: 'https://api.firefreeforest.web.id',
        tokenStore: tokenStore,
        httpClient: MockClient((_) async => http.Response('{}', 200)),
      );

      final fcm = FcmService(
        apiClient: apiClient,
        pushRepository: pushRepo,
        tokenStore: tokenStore,
        localNotifications: local,
        messaging: gateway,
      );

      await fcm.initialize();
      expect(fcm.takePendingDeviceId(), 'FFF-COLD-LOCAL');

      fcm.dispose();
      await gateway.close();
    });
  });

  group('SettingsScreen FCM status', () {
    testWidgets('displays live FCM registration state when FcmService is provided', (tester) async {
      final tokenStore = _MockTokenStore();
      final pushRepo = _MockPushRepository();
      final gateway = _FakeMessagingGateway();
      final local = _SpyLocalNotificationService();
      final apiClient = ApiClient(
        baseUrl: 'https://api.firefreeforest.web.id',
        tokenStore: tokenStore,
        httpClient: MockClient((_) async => http.Response('{}', 200)),
      );
      when(() => tokenStore.readAccessToken()).thenAnswer((_) async => 'jwt');
      when(() => pushRepo.registerToken(any())).thenAnswer((_) async {});

      final fcm = FcmService(
        apiClient: apiClient,
        pushRepository: pushRepo,
        tokenStore: tokenStore,
        localNotifications: local,
        messaging: gateway,
      );
      await fcm.initialize();

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AuthController>.value(
              value: _FakeAuthController(),
            ),
            ChangeNotifierProvider<ThemeController>.value(
              value: ThemeController(settingsStore: AppSettingsStore()),
            ),
            Provider<FcmService>.value(value: fcm),
          ],
          child: const MaterialApp(home: SettingsScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.text('Menunggu sinkronisasi token FCM. Ketuk untuk periksa ulang.'),
        findsOneWidget,
      );

      await fcm.requestPermissionsAndRefresh();
      await tester.pumpAndSettle();

      expect(
        find.text('Izin aktif dan token FCM terdaftar di server.'),
        findsOneWidget,
      );

      fcm.dispose();
      await gateway.close();
    });
  });
}
