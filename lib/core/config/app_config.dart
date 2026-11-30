class AppConfig {
  const AppConfig._();

  static const String productionApiBaseUrl =
      'https://api.firefreeforest.web.id';

  static const String apiBaseUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: productionApiBaseUrl,
  );

  static const String provisioningBaseUrl = String.fromEnvironment(
    'PROVISIONING_BASE_URL',
    defaultValue: 'http://192.168.4.1',
  );

  static const String regionLabel = String.fromEnvironment(
    'REGION_LABEL',
    defaultValue: 'Wilayah pemantauan',
  );

  static const bool allowServerSwitch = bool.fromEnvironment(
    'ALLOW_SERVER_SWITCH',
    defaultValue: true,
  );

  /// Temporary open-demo credentials so evaluators can test the app directly.
  /// Disable at build time via `--dart-define=DEMO_MODE=false`.
  static const bool demoModeEnabled = bool.fromEnvironment(
    'DEMO_MODE',
    defaultValue: true,
  );

  static const String demoEmail = String.fromEnvironment(
    'DEMO_EMAIL',
    defaultValue: 'administrator@firefreeforest.web.id',
  );

  static const String demoPassword = String.fromEnvironment(
    'DEMO_PASSWORD',
    defaultValue: 'FFFH@ndal76',
  );

  static bool get hasDemoCredentials =>
      demoModeEnabled &&
      demoEmail.trim().isNotEmpty &&
      demoPassword.isNotEmpty;

  static const int smokeThresholdAdc = 500;
  static const int smokeMaxAdc = 1024;

  static String get normalizedApiBaseUrl {
    if (apiBaseUrl.endsWith('/')) {
      return apiBaseUrl.substring(0, apiBaseUrl.length - 1);
    }
    return apiBaseUrl;
  }
}
