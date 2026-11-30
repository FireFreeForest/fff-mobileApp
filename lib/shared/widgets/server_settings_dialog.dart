import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/config/app_config.dart';
import '../../core/config/server_config.dart';
import '../../core/network/api_client.dart';
import '../../core/network/api_exception.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';

class ServerSettingsResult {
  const ServerSettingsResult({required this.url, required this.locked});

  final String url;
  final bool locked;
}

class ServerSettingsDialog extends StatefulWidget {
  const ServerSettingsDialog({
    super.key,
    required this.currentUrl,
    this.initialLocked = true,
  });

  final String currentUrl;
  final bool initialLocked;

  @override
  State<ServerSettingsDialog> createState() => _ServerSettingsDialogState();
}

class _ServerSettingsDialogState extends State<ServerSettingsDialog> {
  late final TextEditingController _controller;
  late String _selectedPresetId;
  late bool _locked;
  bool _checking = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _locked = widget.initialLocked;
    final initialUrl = _locked
        ? AppConfig.normalizedApiBaseUrl
        : widget.currentUrl;
    _controller = TextEditingController(text: initialUrl);
    _selectedPresetId =
        ServerConfig.matchPresetId(initialUrl) ?? ServerConfig.customPresetId;
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _onLockChanged(bool locked) {
    if (_checking) return;
    setState(() {
      _locked = locked;
      _error = null;
      if (locked) {
        _selectedPresetId = ServerConfig.presets.first.id;
        _controller.text = AppConfig.normalizedApiBaseUrl;
      }
    });
  }

  void _onPresetChanged(String? presetId) {
    if (_locked || presetId == null) return;
    setState(() {
      _selectedPresetId = presetId;
      _error = null;
      if (presetId != ServerConfig.customPresetId) {
        final preset = ServerConfig.presets.firstWhere(
          (p) => p.id == presetId,
          orElse: () => ServerConfig.presets.first,
        );
        _controller.text = preset.url;
      }
    });
  }

  void _onUrlEdited(String value) {
    if (_locked) return;
    final matched =
        ServerConfig.matchPresetId(value) ?? ServerConfig.customPresetId;
    if (matched != _selectedPresetId || _error != null) {
      setState(() {
        _selectedPresetId = matched;
        _error = null;
      });
    }
  }

  Future<void> _save() async {
    FocusScope.of(context).unfocus();
    setState(() {
      _checking = true;
      _error = null;
    });

    try {
      final rawUrl = _locked
          ? AppConfig.normalizedApiBaseUrl
          : _controller.text;
      final normalized = ServerConfig.normalize(rawUrl);
      await context.read<ApiClient>().probeHealth(normalized);
      if (!mounted) return;
      Navigator.of(
        context,
      ).pop(ServerSettingsResult(url: normalized, locked: _locked));
    } on FormatException catch (error) {
      if (!mounted) return;
      setState(() {
        _checking = false;
        _error = error.message;
      });
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _checking = false;
        _error = error.message;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _checking = false;
        _error = 'Server tidak dapat dihubungi. Periksa alamat dan jaringan.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isEditable = !_locked && !_checking;

    return AlertDialog(
      title: const Text('Server backend'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Koneksi dikunci ke server publik default secara bawaan. Anda dapat membuka kunci untuk memilih preset atau mengedit URL. Koneksi diuji ke /healthz sebelum disimpan.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: context.appTextSecondary,
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            Material(
              color: _locked
                  ? AppColors.primary.withValues(alpha: 0.08)
                  : theme.colorScheme.surfaceContainerHighest,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
                side: BorderSide(
                  color: _locked
                      ? AppColors.primary.withValues(alpha: 0.35)
                      : context.appBorder,
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: SwitchListTile(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md,
                  vertical: 2,
                ),
                secondary: Icon(
                  _locked
                      ? Icons.lock_outline_rounded
                      : Icons.lock_open_rounded,
                  color: _locked ? AppColors.primary : context.appTextSecondary,
                ),
                title: Text(
                  'Kunci ke server default',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                subtitle: Text(
                  _locked
                      ? 'Aktif (${ServerConfig.displayLabel(AppConfig.normalizedApiBaseUrl)})'
                      : 'Terbuka — preset dan URL dapat diedit',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: context.appTextSecondary,
                  ),
                ),
                value: _locked,
                onChanged: _checking ? null : _onLockChanged,
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            DropdownButtonFormField<String>(
              initialValue: _selectedPresetId,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Preset server',
                prefixIcon: Icon(Icons.cloud_outlined),
              ),
              items: [
                ...ServerConfig.presets.map(
                  (preset) => DropdownMenuItem<String>(
                    value: preset.id,
                    child: Text(
                      preset.label,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                const DropdownMenuItem<String>(
                  value: ServerConfig.customPresetId,
                  child: Text('URL Kustom'),
                ),
              ],
              onChanged: isEditable ? _onPresetChanged : null,
            ),
            const SizedBox(height: AppSpacing.md),
            TextField(
              controller: _controller,
              enabled: isEditable,
              readOnly: _locked,
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.done,
              autocorrect: false,
              onChanged: _onUrlEdited,
              onSubmitted: (_) {
                if (!_checking) _save();
              },
              decoration: InputDecoration(
                labelText: 'Alamat server',
                hintText: AppConfig.productionApiBaseUrl,
                prefixIcon: const Icon(Icons.dns_outlined),
                suffixIcon: _locked
                    ? const Icon(Icons.lock_outline_rounded, size: 18)
                    : null,
              ),
            ),
            if (!_locked && _selectedPresetId != ServerConfig.presets.first.id) ...[
              const SizedBox(height: AppSpacing.xs),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: _checking
                      ? null
                      : () => _onPresetChanged(ServerConfig.presets.first.id),
                  icon: const Icon(Icons.restart_alt_rounded, size: 16),
                  label: const Text('Gunakan server publik default'),
                ),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: AppSpacing.sm),
              Text(
                _error!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: AppColors.danger,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _checking ? null : () => Navigator.of(context).pop(),
          child: const Text('Batal'),
        ),
        FilledButton(
          onPressed: _checking ? null : _save,
          child: _checking
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Tes & simpan'),
        ),
      ],
    );
  }
}
