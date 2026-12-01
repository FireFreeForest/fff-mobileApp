import 'dart:async';
import 'dart:convert';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';

import '../core/network/api_client.dart';
import '../core/storage/secure_token_store.dart';
import '../data/push_repository.dart';
import 'local_notification_service.dart';

@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  await Firebase.initializeApp();
  debugPrint('BACKGROUND MESSAGE: ${message.messageId}');

  // Notification messages are displayed automatically by the Android FCM SDK
  // when the app is in background/terminated. Data-only messages need a local
  // notification so a heads-up pop-up still appears.
  if (message.notification == null && message.data.isNotEmpty) {
    final localNotifications = LocalNotificationService();
    await localNotifications.initialize();
    final data = message.data;
    final title =
        data['title']?.toString().trim().isNotEmpty == true
            ? data['title'].toString()
            : 'Peringatan Fire Free Forest';
    final body =
        data['body']?.toString().trim().isNotEmpty == true
            ? data['body'].toString()
            : FcmService.bodyFromData(data);
    await localNotifications.show(
      title: title,
      body: body,
      eventType: data['event_type']?.toString(),
      payload: jsonEncode({'device_id': data['device_id']}),
    );
  }
}

class FcmNotificationStatus {
  const FcmNotificationStatus({
    this.initialized = false,
    this.permissionGranted,
    this.osNotificationsEnabled,
    this.fcmToken,
    this.tokenRegistered = false,
    this.lastError,
  });

  final bool initialized;
  final bool? permissionGranted;
  final bool? osNotificationsEnabled;
  final String? fcmToken;
  final bool tokenRegistered;
  final String? lastError;

  bool get hasToken => fcmToken != null && fcmToken!.isNotEmpty;

  bool get isReady =>
      (permissionGranted ?? osNotificationsEnabled ?? false) &&
      hasToken &&
      tokenRegistered;

  FcmNotificationStatus copyWith({
    bool? initialized,
    Object? permissionGranted = _sentinel,
    Object? osNotificationsEnabled = _sentinel,
    Object? fcmToken = _sentinel,
    bool? tokenRegistered,
    Object? lastError = _sentinel,
  }) {
    return FcmNotificationStatus(
      initialized: initialized ?? this.initialized,
      permissionGranted: permissionGranted == _sentinel
          ? this.permissionGranted
          : permissionGranted as bool?,
      osNotificationsEnabled: osNotificationsEnabled == _sentinel
          ? this.osNotificationsEnabled
          : osNotificationsEnabled as bool?,
      fcmToken: fcmToken == _sentinel ? this.fcmToken : fcmToken as String?,
      tokenRegistered: tokenRegistered ?? this.tokenRegistered,
      lastError: lastError == _sentinel ? this.lastError : lastError as String?,
    );
  }

  static const _sentinel = Object();
}

abstract class MessagingGateway {
  Future<NotificationSettings> requestPermission();
  Future<void> setForegroundNotificationPresentationOptions({
    bool alert = false,
    bool badge = false,
    bool sound = false,
  });
  Future<RemoteMessage?> getInitialMessage();
  Future<String?> getToken();
  Stream<RemoteMessage> get onMessage;
  Stream<RemoteMessage> get onMessageOpenedApp;
  Stream<String> get onTokenRefresh;
}

class FirebaseMessagingGateway implements MessagingGateway {
  FirebaseMessagingGateway({FirebaseMessaging? messaging})
    : _messaging = messaging ?? FirebaseMessaging.instance;

  final FirebaseMessaging _messaging;

  @override
  Future<NotificationSettings> requestPermission() {
    return _messaging.requestPermission(alert: true, badge: true, sound: true);
  }

  @override
  Future<void> setForegroundNotificationPresentationOptions({
    bool alert = false,
    bool badge = false,
    bool sound = false,
  }) {
    return _messaging.setForegroundNotificationPresentationOptions(
      alert: alert,
      badge: badge,
      sound: sound,
    );
  }

  @override
  Future<RemoteMessage?> getInitialMessage() => _messaging.getInitialMessage();

  @override
  Future<String?> getToken() => _messaging.getToken();

  @override
  Stream<RemoteMessage> get onMessage => FirebaseMessaging.onMessage;

  @override
  Stream<RemoteMessage> get onMessageOpenedApp =>
      FirebaseMessaging.onMessageOpenedApp;

  @override
  Stream<String> get onTokenRefresh => _messaging.onTokenRefresh;
}

class FcmService {
  FcmService({
    required this._apiClient,
    required this._pushRepository,
    required this._tokenStore,
    LocalNotificationService? localNotifications,
    MessagingGateway? messaging,
  }) : _localNotifications = localNotifications ?? LocalNotificationService(),
       _messaging = messaging;

  final ApiClient _apiClient;
  final PushRepository _pushRepository;
  final SecureTokenStore _tokenStore;
  final LocalNotificationService _localNotifications;
  MessagingGateway? _messaging;

  MessagingGateway get _gateway => _messaging ??= FirebaseMessagingGateway();

  final StreamController<String> _deviceTapController =
      StreamController<String>.broadcast();

  final ValueNotifier<FcmNotificationStatus> statusNotifier = ValueNotifier(
    const FcmNotificationStatus(),
  );

  StreamSubscription<RemoteMessage>? _onMessageSub;
  StreamSubscription<RemoteMessage>? _onOpenedSub;
  StreamSubscription<String>? _onTokenRefreshSub;

  String? _pendingDeviceId;
  String? _token;
  String? _lastRegisteredToken;
  bool _initialized = false;
  bool _permissionRequested = false;
  Future<void>? _inFlightSync;

  Stream<String> get deviceTaps => _deviceTapController.stream;

  FcmNotificationStatus get status => statusNotifier.value;

  String? takePendingDeviceId() {
    final deviceId = _pendingDeviceId;
    _pendingDeviceId = null;
    return deviceId;
  }

  /// Sets up notification channels, tap handlers, and FCM message streams
  /// without blocking app startup on permission dialogs or GMS token fetch.
  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;

    await _localNotifications.initialize(
      onNotificationTap: _handleNotificationPayload,
    );

    await _gateway.setForegroundNotificationPresentationOptions(
      alert: false,
      badge: true,
      sound: false,
    );

    _onMessageSub = _gateway.onMessage.listen(
      (message) => unawaited(handleForegroundMessage(message)),
    );
    _onOpenedSub = _gateway.onMessageOpenedApp.listen(_handleOpenedMessage);

    final initialMessage = await _gateway.getInitialMessage();
    if (initialMessage != null) {
      _handleOpenedMessage(initialMessage);
    } else {
      final launchPayload = await _localNotifications
          .getLaunchNotificationPayload();
      if (launchPayload != null) {
        _handleNotificationPayload(launchPayload);
      }
    }

    _onTokenRefreshSub = _gateway.onTokenRefresh.listen((newToken) {
      _token = newToken;
      _lastRegisteredToken = null;
      _updateStatus(
        status.copyWith(fcmToken: newToken, tokenRegistered: false),
      );
      unawaited(syncToken(force: true));
    });

    final osEnabled = await _localNotifications.areNotificationsEnabled();
    _updateStatus(
      status.copyWith(
        initialized: true,
        osNotificationsEnabled: osEnabled,
        permissionGranted: osEnabled,
      ),
    );
  }

  /// Requests Android 13+ notification permission once the Activity is mounted,
  /// refreshes the FCM token, and registers it if the user is already signed in.
  Future<void> requestPermissionsAndRefresh() async {
    if (!_initialized) {
      await initialize();
    }

    var granted = await _localNotifications.areNotificationsEnabled();

    if (!_permissionRequested) {
      _permissionRequested = true;
      try {
        final settings = await _gateway.requestPermission();
        final authorized =
            settings.authorizationStatus == AuthorizationStatus.authorized ||
            settings.authorizationStatus == AuthorizationStatus.provisional;
        debugPrint('Notification permission: ${settings.authorizationStatus}');
        granted = await _localNotifications.areNotificationsEnabled() ??
            authorized;
        if (!granted) {
          final localGranted = await _localNotifications.requestPermission();
          if (localGranted != null) {
            granted = localGranted;
          }
        }
      } catch (error) {
        debugPrint('Notification permission request failed: $error');
      }
    } else {
      granted = await _localNotifications.requestPermission() ?? granted;
    }

    _updateStatus(
      status.copyWith(
        permissionGranted: granted,
        osNotificationsEnabled: granted,
      ),
    );

    await _loadToken(forceRefresh: true);
    await syncToken(force: true);
  }

  Future<void> onAppResumed({required bool isAuthenticated}) async {
    final osEnabled = await _localNotifications.areNotificationsEnabled();
    _updateStatus(
      status.copyWith(
        osNotificationsEnabled: osEnabled,
        permissionGranted: osEnabled ?? status.permissionGranted,
      ),
    );

    if (isAuthenticated && (!status.tokenRegistered || !status.hasToken)) {
      await syncToken();
    }
  }

  Future<void> syncToken({bool force = false, bool refreshToken = false}) async {
    if (_inFlightSync != null) {
      await _inFlightSync;
      if (!force) return;
    }

    final future = _performSyncToken(
      force: force,
      refreshToken: refreshToken,
    );
    _inFlightSync = future;
    try {
      await future;
    } finally {
      if (identical(_inFlightSync, future)) {
        _inFlightSync = null;
      }
    }
  }

  Future<void> _performSyncToken({
    required bool force,
    required bool refreshToken,
  }) async {
    final accessToken = await _tokenStore.readAccessToken();
    if (accessToken == null || accessToken.isEmpty) {
      return;
    }

    final token = await _loadToken(forceRefresh: refreshToken);
    if (token == null || token.isEmpty) {
      _updateStatus(
        status.copyWith(
          tokenRegistered: false,
          lastError: status.lastError ?? 'Token FCM belum tersedia dari Google Play Services.',
        ),
      );
      return;
    }

    if (!force && _lastRegisteredToken == token && status.tokenRegistered) {
      return;
    }

    try {
      await _pushRepository.registerToken(token);
      _lastRegisteredToken = token;
      _updateStatus(
        status.copyWith(
          fcmToken: token,
          tokenRegistered: true,
          lastError: null,
        ),
      );
      debugPrint('FCM token registered.');
    } catch (error) {
      _updateStatus(
        status.copyWith(
          fcmToken: token,
          tokenRegistered: false,
          lastError: error.toString(),
        ),
      );
      debugPrint('FCM token registration failed: $error');
    }
  }

  Future<void> unregisterToken() async {
    final token = _token ?? await _loadToken();
    _lastRegisteredToken = null;
    _updateStatus(status.copyWith(tokenRegistered: false));
    if (token == null || token.isEmpty) return;

    try {
      await _pushRepository.deleteToken(token);
      debugPrint('FCM token removed.');
    } catch (error) {
      debugPrint('FCM token removal failed: $error');
    }
  }

  Future<String?> _loadToken({bool forceRefresh = false}) async {
    if (!forceRefresh && _token != null && _token!.isNotEmpty) {
      return _token;
    }

    try {
      _token = await _gateway.getToken();
      if (_token != null && _token!.isNotEmpty) {
        _updateStatus(status.copyWith(fcmToken: _token, lastError: null));
      }
    } catch (error) {
      _updateStatus(status.copyWith(lastError: error.toString()));
      debugPrint('FCM token unavailable: $error');
    }
    return _token;
  }

  @visibleForTesting
  Future<void> handleForegroundMessage(RemoteMessage message) async {
    final data = message.data;
    final rawTitle = message.notification?.title ?? data['title']?.toString();
    final title = (rawTitle != null && rawTitle.trim().isNotEmpty)
        ? rawTitle
        : 'Peringatan Fire Free Forest';
    final rawBody = message.notification?.body ?? data['body']?.toString();
    final body = (rawBody != null && rawBody.trim().isNotEmpty)
        ? rawBody
        : bodyFromData(data);

    await _localNotifications.show(
      title: title,
      body: body,
      eventType: data['event_type']?.toString(),
      payload: jsonEncode({'device_id': data['device_id']}),
    );
  }

  void _handleOpenedMessage(RemoteMessage message) {
    final deviceId = message.data['device_id']?.toString();
    if (deviceId != null && deviceId.isNotEmpty) {
      _emitDevice(deviceId);
    }
  }

  void _handleNotificationPayload(String? payload) {
    if (payload == null || payload.isEmpty) return;

    try {
      final decoded = jsonDecode(payload);
      if (decoded is Map) {
        final deviceId = decoded['device_id']?.toString();
        if (deviceId != null && deviceId.isNotEmpty) {
          _emitDevice(deviceId);
        }
      }
    } catch (error) {
      debugPrint('Invalid notification payload: $error');
    }
  }

  void _emitDevice(String deviceId) {
    _pendingDeviceId = deviceId;
    if (!_deviceTapController.isClosed) {
      _deviceTapController.add(deviceId);
    }
  }

  void _updateStatus(FcmNotificationStatus next) {
    statusNotifier.value = next;
  }

  static String bodyFromData(Map<String, dynamic> data) {
    final deviceName = data['device_name']?.toString();
    final eventType = data['event_type']?.toString();

    if (deviceName != null && deviceName.isNotEmpty) {
      return 'Peringatan dari $deviceName';
    }
    if (eventType != null && eventType.isNotEmpty) {
      return 'Peringatan baru: $eventType';
    }
    return 'Peringatan baru diterima.';
  }

  void dispose() {
    unawaited(_onMessageSub?.cancel());
    unawaited(_onOpenedSub?.cancel());
    unawaited(_onTokenRefreshSub?.cancel());
    statusNotifier.dispose();
    _deviceTapController.close();
    _apiClient.close();
  }
}
