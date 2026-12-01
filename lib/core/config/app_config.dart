class AppConfig {
  const AppConfig._();

  static const String apiBaseUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: '',
  );

  static const String provisioningBaseUrl = String.fromEnvironment(
    'PROVISIONING_BASE_URL',
    defaultValue: 'http://192.168.4.1',
  );

  static const String regionLabel = String.fromEnvironment(
    'REGION_LABEL',
    defaultValue: 'Wilayah pemantauan',
  );

  static const int smokeThresholdAdc = 500;
  static const int smokeMaxAdc = 1024;

  static String get normalizedApiBaseUrl {
    final trimmed = apiBaseUrl.trim();
    if (trimmed.endsWith('/')) {
      return trimmed.substring(0, trimmed.length - 1);
    }
    return trimmed;
  }

  static bool get hasApiBaseUrl => normalizedApiBaseUrl.isNotEmpty;
}
