import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../models/token_pair.dart';
import '../config/server_config.dart';
import '../storage/secure_token_store.dart';
import '../utils/json_utils.dart';
import 'api_exception.dart';

class ApiClient {
  ApiClient({
    required String baseUrl,
    required this._tokenStore,
    http.Client? httpClient,
  }) : _baseUrl = baseUrl.trim().isEmpty ? '' : ServerConfig.normalize(baseUrl),
       _httpClient = httpClient ?? http.Client();

  String _baseUrl;
  final SecureTokenStore _tokenStore;
  final http.Client _httpClient;

  String get baseUrl => _baseUrl;
  bool get isConfigured => _baseUrl.isNotEmpty;

  Future<bool>? _refreshFuture;
  void Function()? onUnauthorized;

  void updateBaseUrl(String baseUrl) {
    final normalized = baseUrl.trim().isEmpty
        ? ''
        : ServerConfig.normalize(baseUrl);
    if (normalized == _baseUrl) return;
    _baseUrl = normalized;
    _refreshFuture = null;
  }

  Future<void> probeHealth(String baseUrl) async {
    final normalized = ServerConfig.normalize(baseUrl);
    final response = await _raw('GET', Uri.parse('$normalized/healthz'));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _toException(response);
    }
  }

  Future<Map<String, dynamic>> getJson(
    String path, {
    Map<String, String>? query,
    bool authenticated = true,
  }) async {
    final response = await _send(
      'GET',
      path,
      query: query,
      authenticated: authenticated,
    );
    return _decodeObject(response);
  }

  Future<dynamic> getAnyJson(
    String path, {
    Map<String, String>? query,
    bool authenticated = true,
  }) async {
    final response = await _send(
      'GET',
      path,
      query: query,
      authenticated: authenticated,
    );
    final raw = response.body.trim();
    if (raw.isEmpty) return null;
    try {
      return jsonDecode(raw);
    } catch (_) {
      throw const ApiException(
        'Respons server tidak dapat dibaca.',
        code: 'invalid_response',
      );
    }
  }

  Future<http.StreamedResponse> sendStream(
    String method,
    String path, {
    Map<String, String>? query,
    Map<String, dynamic>? body,
    bool authenticated = true,
    Duration timeout = const Duration(seconds: 90),
  }) async {
    final uri = _buildUri(path, query);
    var token = authenticated ? await _tokenStore.readAccessToken() : null;
    var response = await _rawStream(
      method,
      uri,
      body: body,
      token: token,
      timeout: timeout,
    );

    if (authenticated && response.statusCode == 401 && !_isAuthPath(path)) {
      await response.stream.drain<void>();
      final refreshed = await _refreshAccessToken();
      if (refreshed) {
        token = await _tokenStore.readAccessToken();
        response = await _rawStream(
          method,
          uri,
          body: body,
          token: token,
          timeout: timeout,
        );
        if (response.statusCode == 401) {
          await response.stream.drain<void>();
          await _tokenStore.clear();
          onUnauthorized?.call();
          throw const ApiException(
            'Sesi berakhir. Silakan masuk kembali.',
            code: 'unauthorized',
            statusCode: 401,
          );
        }
      } else {
        await _tokenStore.clear();
        onUnauthorized?.call();
        throw const ApiException(
          'Sesi berakhir. Silakan masuk kembali.',
          code: 'unauthorized',
          statusCode: 401,
        );
      }
    }

    if (response.statusCode >= 200 && response.statusCode < 300) {
      return response;
    }

    final errorBytes = await response.stream.toBytes();
    final errorBody = utf8.decode(errorBytes, allowMalformed: true);
    throw _toExceptionFromParts(
      response.statusCode,
      response.headers,
      errorBody,
    );
  }

  Future<Map<String, dynamic>> postJson(
    String path, {
    Map<String, String>? query,
    Map<String, dynamic>? body,
    bool authenticated = true,
    String? idempotencyKey,
    Duration timeout = const Duration(seconds: 25),
  }) async {
    final response = await _send(
      'POST',
      path,
      query: query,
      body: body,
      authenticated: authenticated,
      idempotencyKey: idempotencyKey,
      timeout: timeout,
    );
    return _decodeObject(response);
  }

  Future<Map<String, dynamic>> patchJson(
    String path, {
    Map<String, String>? query,
    Map<String, dynamic>? body,
    bool authenticated = true,
  }) async {
    final response = await _send(
      'PATCH',
      path,
      query: query,
      body: body,
      authenticated: authenticated,
    );
    return _decodeObject(response);
  }

  Future<void> delete(
    String path, {
    Map<String, String>? query,
    bool authenticated = true,
  }) async {
    await _send('DELETE', path, query: query, authenticated: authenticated);
  }

  Future<http.Response> _send(
    String method,
    String path, {
    Map<String, String>? query,
    Map<String, dynamic>? body,
    bool authenticated = true,
    String? idempotencyKey,
    Duration timeout = const Duration(seconds: 25),
  }) async {
    final uri = _buildUri(path, query);
    var token = authenticated ? await _tokenStore.readAccessToken() : null;
    var response = await _raw(
      method,
      uri,
      body: body,
      token: token,
      idempotencyKey: idempotencyKey,
      timeout: timeout,
    );

    if (authenticated && response.statusCode == 401 && !_isAuthPath(path)) {
      final refreshed = await _refreshAccessToken();
      if (refreshed) {
        token = await _tokenStore.readAccessToken();
        response = await _raw(
          method,
          uri,
          body: body,
          token: token,
          idempotencyKey: idempotencyKey,
          timeout: timeout,
        );

        if (response.statusCode == 401) {
          await _tokenStore.clear();
          onUnauthorized?.call();
          throw const ApiException(
            'Sesi berakhir. Silakan masuk kembali.',
            code: 'unauthorized',
            statusCode: 401,
          );
        }
      } else {
        await _tokenStore.clear();
        onUnauthorized?.call();
        throw const ApiException(
          'Sesi berakhir. Silakan masuk kembali.',
          code: 'unauthorized',
          statusCode: 401,
        );
      }
    }

    if (response.statusCode >= 200 && response.statusCode < 300) {
      return response;
    }

    throw _toException(response);
  }

  Future<http.Response> _raw(
    String method,
    Uri uri, {
    Map<String, dynamic>? body,
    String? token,
    String? idempotencyKey,
    Duration timeout = const Duration(seconds: 25),
  }) async {
    final headers = <String, String>{'Accept': 'application/json'};
    if (body != null) {
      headers['Content-Type'] = 'application/json';
    }
    if (token != null && token.isNotEmpty) {
      headers['Authorization'] = 'Bearer $token';
    }
    if (idempotencyKey != null && idempotencyKey.isNotEmpty) {
      headers['Idempotency-Key'] = idempotencyKey;
    }

    try {
      late final Future<http.Response> request;
      switch (method) {
        case 'GET':
          request = _httpClient.get(uri, headers: headers);
          break;
        case 'POST':
          request = _httpClient.post(
            uri,
            headers: headers,
            body: body == null ? null : jsonEncode(body),
          );
          break;
        case 'PATCH':
          request = _httpClient.patch(
            uri,
            headers: headers,
            body: body == null ? null : jsonEncode(body),
          );
          break;
        case 'DELETE':
          request = _httpClient.delete(uri, headers: headers);
          break;
        default:
          throw ApiException('Metode HTTP tidak didukung: $method');
      }

      return await request.timeout(timeout);
    } on TimeoutException {
      throw const ApiException(
        'Waktu koneksi habis. Periksa jaringan lalu coba lagi.',
        code: 'timeout',
      );
    } on http.ClientException {
      throw const ApiException(
        'Tidak dapat terhubung ke server. Periksa koneksi internet.',
        code: 'network',
      );
    }
  }

  Future<http.StreamedResponse> _rawStream(
    String method,
    Uri uri, {
    Map<String, dynamic>? body,
    String? token,
    required Duration timeout,
  }) async {
    final request = http.Request(method, uri);
    request.headers['Accept'] = 'text/event-stream, application/json';
    if (body != null) {
      request.headers['Content-Type'] = 'application/json';
      request.body = jsonEncode(body);
    }
    if (token != null && token.isNotEmpty) {
      request.headers['Authorization'] = 'Bearer $token';
    }

    try {
      return await _httpClient.send(request).timeout(timeout);
    } on TimeoutException {
      throw const ApiException(
        'Waktu koneksi asisten habis. Periksa jaringan lalu coba lagi.',
        code: 'timeout',
      );
    } on http.ClientException {
      throw const ApiException(
        'Tidak dapat terhubung ke server. Periksa koneksi internet.',
        code: 'network',
      );
    }
  }

  Future<bool> _refreshAccessToken() {
    final running = _refreshFuture;
    if (running != null) {
      return running;
    }

    final future = _performRefresh();
    _refreshFuture = future;
    future.whenComplete(() {
      _refreshFuture = null;
    });
    return future;
  }

  Future<bool> _performRefresh() async {
    final refreshToken = await _tokenStore.readRefreshToken();
    if (refreshToken == null || refreshToken.isEmpty) {
      return false;
    }

    try {
      final response = await _raw(
        'POST',
        _buildUri('/api/v1/auth/refresh', null),
        body: {'refresh_token': refreshToken},
      );

      if (response.statusCode != 200) {
        return false;
      }

      final decoded = _decodeObject(response);
      final data = parseMap(decoded['data']);
      final tokens = TokenPair.fromJson(data);
      if (tokens.accessToken.isEmpty || tokens.refreshToken.isEmpty) {
        return false;
      }

      await _tokenStore.saveTokens(tokens);
      return true;
    } catch (_) {
      return false;
    }
  }

  Uri _buildUri(String path, Map<String, String>? query) {
    if (_baseUrl.isEmpty) {
      throw const ApiException(
        'Endpoint server belum dikonfigurasi. Jalankan build dengan API_BASE_URL.',
        code: 'missing_api_base_url',
      );
    }
    final normalizedPath = path.startsWith('/') ? path : '/$path';
    final uri = Uri.parse('$_baseUrl$normalizedPath');
    if (query == null || query.isEmpty) {
      return uri;
    }
    return uri.replace(queryParameters: {...uri.queryParameters, ...query});
  }

  bool _isAuthPath(String path) {
    return path.contains('/auth/login') || path.contains('/auth/refresh');
  }

  Map<String, dynamic> _decodeObject(http.Response response) {
    final raw = response.body.trim();
    if (raw.isEmpty) {
      return const {};
    }

    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return decoded;
      }
      if (decoded is Map) {
        return parseMap(decoded);
      }
    } catch (_) {
      throw const ApiException(
        'Respons server tidak dapat dibaca.',
        code: 'invalid_response',
      );
    }

    throw const ApiException(
      'Respons server tidak sesuai.',
      code: 'invalid_response',
    );
  }

  ApiException _toException(http.Response response) {
    return _toExceptionFromParts(
      response.statusCode,
      response.headers,
      response.body,
    );
  }

  ApiException _toExceptionFromParts(
    int statusCode,
    Map<String, String> headers,
    String rawBody,
  ) {
    var code = 'http_$statusCode';
    var message = _defaultMessage(statusCode);
    final retryAfter = int.tryParse(headers['retry-after'] ?? '');

    try {
      final raw = rawBody.trim();
      if (raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          final map = parseMap(decoded);
          final error = parseMap(map['error']);
          code = error['code']?.toString() ?? map['code']?.toString() ?? code;
          message =
              error['message']?.toString() ??
              map['message']?.toString() ??
              message;
        }
      }
    } catch (_) {
      // Keep the fallback message when the error body is not valid JSON.
    }

    return ApiException(
      message,
      code: code,
      statusCode: statusCode,
      retryAfterSeconds: retryAfter,
    );
  }

  String _defaultMessage(int statusCode) {
    switch (statusCode) {
      case 400:
        return 'Permintaan tidak valid.';
      case 401:
        return 'Sesi berakhir. Silakan masuk kembali.';
      case 403:
        return 'Anda tidak memiliki akses untuk tindakan ini.';
      case 404:
        return 'Data tidak ditemukan.';
      case 409:
        return 'Data sedang diproses atau sudah ada.';
      case 422:
        return 'Data yang dikirim belum valid.';
      case 429:
        return 'Terlalu banyak percobaan. Coba lagi nanti.';
      default:
        return 'Terjadi kesalahan pada server.';
    }
  }

  void close() {
    _httpClient.close();
  }
}
