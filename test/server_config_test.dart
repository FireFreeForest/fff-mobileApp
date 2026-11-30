import 'package:firefreeforest/core/config/app_config.dart';
import 'package:firefreeforest/core/config/server_config.dart';
import 'package:firefreeforest/core/network/api_client.dart';
import 'package:firefreeforest/core/storage/app_settings_store.dart';
import 'package:firefreeforest/core/storage/secure_token_store.dart';
import 'package:firefreeforest/shared/widgets/server_settings_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';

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
  });

  test('displayLabel hides scheme and trailing path', () {
    expect(
      ServerConfig.displayLabel('http://192.168.1.12:8080'),
      '192.168.1.12:8080',
    );
  });

  testWidgets('server dialog locks to default by default and allows unlocking to edit', (
    tester,
  ) async {
    final probedUrls = <String>[];
    final apiClient = ApiClient(
      baseUrl: 'https://api.firefreeforest.web.id',
      tokenStore: SecureTokenStore(),
      httpClient: MockClient((request) async {
        probedUrls.add(request.url.toString());
        return http.Response('{"status":"ok"}', 200);
      }),
    );
    ServerSettingsResult? savedResult;

    await tester.pumpWidget(
      Provider<ApiClient>.value(
        value: apiClient,
        child: MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  savedResult = await showDialog<ServerSettingsResult>(
                    context: context,
                    builder: (_) => const ServerSettingsDialog(
                      currentUrl: 'http://old-server:8080',
                    ),
                  );
                },
                child: const Text('Buka'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Buka'));
    await tester.pumpAndSettle();

    // Locked by default: field is disabled and shows default public URL.
    final lockedField = tester.widget<TextField>(find.byType(TextField));
    expect(lockedField.enabled, isFalse);
    expect(lockedField.controller?.text, AppConfig.productionApiBaseUrl);

    // Unlock via SwitchListTile, edit custom URL, then probe & save.
    await tester.tap(find.byType(SwitchListTile));
    await tester.pumpAndSettle();
    final unlockedField = tester.widget<TextField>(find.byType(TextField));
    expect(unlockedField.enabled, isTrue);

    await tester.enterText(find.byType(TextField), '192.168.1.12:8080');
    await tester.tap(find.text('Tes & simpan'));
    await tester.pumpAndSettle();

    expect(probedUrls, ['http://192.168.1.12:8080/healthz']);
    expect(savedResult?.url, 'http://192.168.1.12:8080');
    expect(savedResult?.locked, isFalse);
  });

  test('AppSettingsStore defaults to locked public server and respects unlock', () async {
    final storage = _MemorySecureStorage();
    final store = AppSettingsStore(storage: storage);

    expect(await store.readServerLocked(), isTrue);
    await store.saveApiBaseUrl('http://192.168.1.50:8080');
    // Still locked -> ignores stored custom URL and forces default public URL.
    expect(
      await store.resolveEffectiveBaseUrl(),
      'https://api.firefreeforest.web.id',
    );

    // Unlock -> resolves stored custom URL.
    await store.saveServerLocked(false);
    expect(await store.readServerLocked(), isFalse);
    expect(
      await store.resolveEffectiveBaseUrl(),
      'http://192.168.1.50:8080',
    );
  });

  test('default API base URL points to public backend and allows server switch', () {
    expect(AppConfig.apiBaseUrl, 'https://api.firefreeforest.web.id');
    expect(AppConfig.allowServerSwitch, isTrue);
    expect(
      ServerConfig.normalize('api.firefreeforest.web.id'),
      'https://api.firefreeforest.web.id',
    );
    expect(
      ServerConfig.matchPresetId('https://api.firefreeforest.web.id/'),
      'production',
    );
    expect(
      ServerConfig.matchPresetId('http://custom.example.com:8080'),
      ServerConfig.customPresetId,
    );
  });
}
