import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../config/app_config.dart';
import '../config/server_config.dart';

class AppSettingsStore {
  AppSettingsStore({FlutterSecureStorage? storage})
    : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;

  static const _apiBaseUrlKey = 'api_base_url';
  static const _serverLockedKey = 'server_locked';
  static const _themeModeKey = 'theme_mode';

  Future<String?> readApiBaseUrl() async {
    final value = await _storage.read(key: _apiBaseUrlKey);
    final trimmed = value?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;
    return trimmed;
  }

  Future<void> saveApiBaseUrl(String value) {
    return _storage.write(key: _apiBaseUrlKey, value: value.trim());
  }

  /// Defaults to `true` so the app stays locked on the public production
  /// backend until the user explicitly unlocks server editing.
  Future<bool> readServerLocked() async {
    final value = await _storage.read(key: _serverLockedKey);
    if (value == null) return true;
    return value.trim().toLowerCase() != 'false';
  }

  Future<void> saveServerLocked(bool locked) {
    return _storage.write(
      key: _serverLockedKey,
      value: locked ? 'true' : 'false',
    );
  }

  Future<String> resolveEffectiveBaseUrl() async {
    if (!AppConfig.allowServerSwitch) {
      return AppConfig.normalizedApiBaseUrl;
    }
    final locked = await readServerLocked();
    if (locked) {
      return AppConfig.normalizedApiBaseUrl;
    }
    final storedBaseUrl = await readApiBaseUrl();
    return ServerConfig.normalizeOrDefault(
      storedBaseUrl,
      AppConfig.normalizedApiBaseUrl,
    );
  }

  Future<String?> readThemeMode() => _storage.read(key: _themeModeKey);

  Future<void> saveThemeMode(String value) {
    return _storage.write(key: _themeModeKey, value: value);
  }
}
