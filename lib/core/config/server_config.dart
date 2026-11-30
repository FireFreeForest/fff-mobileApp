class ServerPreset {
  const ServerPreset({
    required this.id,
    required this.label,
    required this.url,
    required this.description,
  });

  final String id;
  final String label;
  final String url;
  final String description;
}

class ServerConfig {
  const ServerConfig._();

  static const String customPresetId = 'custom';

  static const List<ServerPreset> presets = [
    ServerPreset(
      id: 'production',
      label: 'Server Publik (Default)',
      url: 'https://api.firefreeforest.web.id',
      description: 'API resmi Fire Free Forest',
    ),
    ServerPreset(
      id: 'emulator',
      label: 'Emulator Android (Lokal)',
      url: 'http://10.0.2.2:8080',
      description: 'Backend lokal via Android emulator',
    ),
    ServerPreset(
      id: 'localhost',
      label: 'Localhost',
      url: 'http://localhost:8080',
      description: 'Backend lokal di perangkat yang sama',
    ),
  ];

  static String? matchPresetId(String rawUrl) {
    try {
      final normalized = normalize(rawUrl);
      for (final preset in presets) {
        if (normalize(preset.url) == normalized) {
          return preset.id;
        }
      }
    } on FormatException {
      return customPresetId;
    }
    return customPresetId;
  }

  static String normalize(String raw) {
    var value = raw.trim();
    if (value.isEmpty) {
      throw const FormatException('Alamat server wajib diisi.');
    }

    if (value.contains(RegExp(r'\s'))) {
      throw const FormatException(
        'Gunakan alamat http:// atau https:// yang valid.',
      );
    }

    if (!value.contains('://')) {
      final hostPart = value.split('/').first;
      value = _isLocalOrPlainHttpHost(hostPart)
          ? 'http://$value'
          : 'https://$value';
    }

    final uri = Uri.tryParse(value);
    if (uri == null ||
        !uri.hasScheme ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      throw const FormatException(
        'Gunakan alamat http:// atau https:// yang valid.',
      );
    }
    if (uri.userInfo.isNotEmpty) {
      throw const FormatException(
        'Alamat server tidak boleh berisi kredensial.',
      );
    }

    var path = uri.path;
    while (path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }

    return Uri(
      scheme: uri.scheme,
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
      path: path,
    ).toString();
  }

  static bool _isLocalOrPlainHttpHost(String hostPort) {
    final lower = hostPort.toLowerCase();
    final colonIndex = lower.indexOf(':');
    final host = colonIndex >= 0 ? lower.substring(0, colonIndex) : lower;
    if (colonIndex >= 0) return true;
    if (host == 'localhost' ||
        host == '127.0.0.1' ||
        host == '10.0.2.2' ||
        host == '0.0.0.0' ||
        host.endsWith('.local')) {
      return true;
    }
    return RegExp(r'^\d{1,3}(\.\d{1,3}){3}$').hasMatch(host);
  }

  static String normalizeOrDefault(String? raw, String fallback) {
    try {
      return normalize(raw ?? fallback);
    } on FormatException {
      return normalize(fallback);
    }
  }

  static String displayLabel(String baseUrl) {
    final uri = Uri.tryParse(baseUrl);
    if (uri == null || uri.host.isEmpty) return baseUrl;
    final port = uri.hasPort ? ':${uri.port}' : '';
    return '${uri.host}$port';
  }
}
