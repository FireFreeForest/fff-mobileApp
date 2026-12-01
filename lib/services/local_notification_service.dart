import 'package:flutter_local_notifications/flutter_local_notifications.dart';

enum FireAlertChannel {
  fire(
    id: 'fire_alerts_fire',
    name: 'Kebakaran',
    description: 'Notifikasi darurat kebakaran Fire Free Forest',
    sound: 'notif_fire',
  ),
  warning(
    id: 'fire_alerts_warning',
    name: 'Peringatan',
    description: 'Notifikasi peringatan Fire Free Forest',
    sound: 'notif_smoke',
  ),
  sensorError(
    id: 'fire_alerts_error',
    name: 'Error sensor',
    description: 'Notifikasi error sensor Fire Free Forest',
    sound: 'notif_sensor_error',
  );

  const FireAlertChannel({
    required this.id,
    required this.name,
    required this.description,
    required this.sound,
  });

  final String id;
  final String name;
  final String description;
  final String sound;

  AndroidNotificationChannel get androidChannel => AndroidNotificationChannel(
    id,
    name,
    description: description,
    importance: Importance.max,
    playSound: true,
    sound: RawResourceAndroidNotificationSound(sound),
    enableVibration: true,
    showBadge: true,
  );

  static FireAlertChannel fromEventType(String? eventType) {
    switch (eventType?.trim().toUpperCase()) {
      case 'FIRE_DETECTED':
        return FireAlertChannel.fire;
      case 'SENSOR_ERROR':
      case 'DEVICE_OFFLINE':
        return FireAlertChannel.sensorError;
      case 'LOW_BATTERY':
        return FireAlertChannel.warning;
      default:
        return FireAlertChannel.warning;
    }
  }
}

class LocalNotificationService {
  LocalNotificationService({FlutterLocalNotificationsPlugin? plugin})
    : _plugin = plugin ?? FlutterLocalNotificationsPlugin(),
      _nextId = DateTime.now().millisecondsSinceEpoch & 0x7fffffff;

  final FlutterLocalNotificationsPlugin _plugin;
  int _nextId;
  bool _initialized = false;

  Future<void> initialize({
    void Function(String? payload)? onNotificationTap,
  }) async {
    if (_initialized) return;

    const androidSettings = AndroidInitializationSettings(
      '@drawable/ic_stat_notification',
    );

    await _plugin.initialize(
      settings: const InitializationSettings(android: androidSettings),
      onDidReceiveNotificationResponse: (response) {
        onNotificationTap?.call(response.payload);
      },
    );

    final androidPlugin = _plugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();

    for (final channel in FireAlertChannel.values) {
      await androidPlugin?.createNotificationChannel(channel.androidChannel);
    }
    _initialized = true;
  }

  Future<bool?> requestPermission() async {
    return _plugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >()
        ?.requestNotificationsPermission();
  }

  Future<bool?> areNotificationsEnabled() async {
    return _plugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >()
        ?.areNotificationsEnabled();
  }

  Future<String?> getLaunchNotificationPayload() async {
    final details = await _plugin.getNotificationAppLaunchDetails();
    if (details?.didNotificationLaunchApp ?? false) {
      return details?.notificationResponse?.payload;
    }
    return null;
  }

  Future<void> show({
    required String title,
    required String body,
    String? eventType,
    String? payload,
    int? id,
  }) async {
    final channel = FireAlertChannel.fromEventType(eventType);
    final androidDetails = AndroidNotificationDetails(
      channel.id,
      channel.name,
      channelDescription: channel.description,
      importance: Importance.max,
      priority: Priority.max,
      playSound: true,
      sound: RawResourceAndroidNotificationSound(channel.sound),
      icon: '@drawable/ic_stat_notification',
      ticker: title,
      visibility: NotificationVisibility.public,
      category: channel == FireAlertChannel.fire
          ? AndroidNotificationCategory.alarm
          : AndroidNotificationCategory.status,
      styleInformation: BigTextStyleInformation(body),
      channelShowBadge: true,
      enableVibration: true,
    );

    final notificationId = id ?? _allocateNotificationId();
    await _plugin.show(
      id: notificationId,
      title: title,
      body: body,
      notificationDetails: NotificationDetails(android: androidDetails),
      payload: payload,
    );
  }

  int _allocateNotificationId() {
    _nextId = (_nextId + 1) & 0x7fffffff;
    if (_nextId == 0) {
      _nextId = 1;
    }
    return _nextId;
  }
}
