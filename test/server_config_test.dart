import 'package:firefreeforest/core/config/app_config.dart';
import 'package:firefreeforest/core/config/server_config.dart';
import 'package:firefreeforest/core/storage/app_settings_store.dart';
import 'package:firefreeforest/models/device.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

class _MemorySecureStorage extends FlutterSecureStorage {
  final Map<String, String> values = {};

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => values[key];

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }
}

void main() {
  test('normalizes host without scheme and trims trailing slash', () {
    expect(
      ServerConfig.normalize(' 192.168.1.12:8080/ '),
      'http://192.168.1.12:8080',
    );
    expect(
      ServerConfig.normalize('api.example.com/'),
      'https://api.example.com',
    );
  });

  test('preserves https and a base path', () {
    expect(
      ServerConfig.normalize('https://api.example.com/fff/'),
      'https://api.example.com/fff',
    );
  });

  test('rejects empty, invalid, credentialed, and non-http URLs', () {
    expect(() => ServerConfig.normalize(' '), throwsFormatException);
    expect(
      () => ServerConfig.normalize('ftp://example.com'),
      throwsFormatException,
    );
    expect(
      () => ServerConfig.normalize('http://user:pass@example.com'),
      throwsFormatException,
    );
  });

  test('normalizeOrDefault falls back safely', () {
    expect(
      ServerConfig.normalizeOrDefault('not a url', 'http://localhost:8080'),
      'http://localhost:8080',
    );
    expect(ServerConfig.normalizeOrDefault('not a url', ''), '');
  });

  test('displayLabel hides scheme and trailing path', () {
    expect(
      ServerConfig.displayLabel('http://192.168.1.12:8080'),
      '192.168.1.12:8080',
    );
  });

  test('AppConfig defaults to empty API_BASE_URL without hardcoded secrets', () {
    if (!AppConfig.hasApiBaseUrl) {
      expect(AppConfig.apiBaseUrl, isEmpty);
      expect(AppConfig.normalizedApiBaseUrl, isEmpty);
    }
  });

  test('AppSettingsStore resolves effective base URL strictly from AppConfig', () async {
    final storage = _MemorySecureStorage();
    storage.values['api_base_url'] = 'http://stale-local-override:8080';
    final store = AppSettingsStore(storage: storage);

    expect(
      await store.resolveEffectiveBaseUrl(),
      AppConfig.normalizedApiBaseUrl,
    );
  });

  test('Device.hasLocation validates finite WGS84 coordinates', () {
    const valid = Device(
      id: '1',
      deviceId: 'FFF-01',
      name: 'Node',
      locationName: 'Lokasi',
      status: DeviceConnection.online,
      firmwareVersion: '1.0.0',
      latitude: -2.2,
      longitude: 113.9,
    );
    const outOfRangeLat = Device(
      id: '2',
      deviceId: 'FFF-02',
      name: 'Node 2',
      locationName: 'Lokasi',
      status: DeviceConnection.online,
      firmwareVersion: '1.0.0',
      latitude: 95.0,
      longitude: 113.9,
    );
    const nanLng = Device(
      id: '3',
      deviceId: 'FFF-03',
      name: 'Node 3',
      locationName: 'Lokasi',
      status: DeviceConnection.online,
      firmwareVersion: '1.0.0',
      latitude: -2.2,
      longitude: double.nan,
    );

    expect(valid.hasLocation, isTrue);
    expect(outOfRangeLat.hasLocation, isFalse);
    expect(nanLng.hasLocation, isFalse);
  });
}
