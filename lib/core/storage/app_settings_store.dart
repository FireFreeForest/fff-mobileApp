import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../config/app_config.dart';
import '../config/server_config.dart';

class AppSettingsStore {
  AppSettingsStore({FlutterSecureStorage? storage})
    : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;

  static const _themeModeKey = 'theme_mode';

  Future<String> resolveEffectiveBaseUrl() async {
    final configured = AppConfig.normalizedApiBaseUrl;
    if (configured.isEmpty) return '';
    return ServerConfig.normalize(configured);
  }

  Future<String?> readThemeMode() => _storage.read(key: _themeModeKey);

  Future<void> saveThemeMode(String value) {
    return _storage.write(key: _themeModeKey, value: value);
  }
}
