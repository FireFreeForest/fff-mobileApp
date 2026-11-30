import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../core/config/app_config.dart';
import '../../core/config/server_config.dart';
import '../../core/network/api_client.dart';
import '../../core/storage/app_settings_store.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../services/realtime_service.dart';
import '../../shared/widgets/app_header.dart';
import '../../shared/widgets/app_logo.dart';
import '../../shared/widgets/server_settings_dialog.dart';
import '../../shared/widgets/surface_card.dart';
import '../../state/auth_controller.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key, this.prefillDemo});

  /// Overrides [AppConfig.hasDemoCredentials] when provided (useful in tests).
  final bool? prefillDemo;

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _formKey = GlobalKey<FormState>();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();

  bool _obscurePassword = true;
  bool _serverLocked = true;
  bool _showDemoCredentials = false;

  bool get _demoEnabled => widget.prefillDemo ?? AppConfig.hasDemoCredentials;

  bool get _isUsingDemoValues =>
      _demoEnabled &&
      _emailController.text.trim() == AppConfig.demoEmail &&
      _passwordController.text == AppConfig.demoPassword;

  @override
  void initState() {
    super.initState();
    if (_demoEnabled) {
      _emailController.text = AppConfig.demoEmail;
      _passwordController.text = AppConfig.demoPassword;
    }
    _emailController.addListener(_onFormTextChanged);
    _passwordController.addListener(_onFormTextChanged);
    _loadServerLock();
  }

  void _onFormTextChanged() {
    if (!mounted) return;
    setState(() {});
  }

  Future<void> _loadServerLock() async {
    try {
      final locked = await context.read<AppSettingsStore>().readServerLocked();
      if (!mounted) return;
      setState(() => _serverLocked = locked);
    } catch (_) {}
  }

  @override
  void dispose() {
    _emailController.removeListener(_onFormTextChanged);
    _passwordController.removeListener(_onFormTextChanged);
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  void _fillDemoCredentials() {
    context.read<AuthController>().clearError();
    setState(() {
      _emailController.text = AppConfig.demoEmail;
      _passwordController.text = AppConfig.demoPassword;
    });
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(content: Text('Kredensial akun demo diisikan.')),
      );
  }

  void _clearCredentials() {
    context.read<AuthController>().clearError();
    setState(() {
      _emailController.clear();
      _passwordController.clear();
    });
  }

  Future<void> _copyText(String value, String label) async {
    await Clipboard.setData(ClipboardData(text: value));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text('$label disalin ke clipboard.')));
  }

  Future<void> _editServer() async {
    final apiClient = context.read<ApiClient>();
    final settingsStore = context.read<AppSettingsStore>();
    final realtimeService = context.read<RealtimeService>();

    final result = await showDialog<ServerSettingsResult>(
      context: context,
      builder: (_) => ServerSettingsDialog(
        currentUrl: apiClient.baseUrl,
        initialLocked: _serverLocked,
      ),
    );
    if (result == null || !mounted) return;

    await settingsStore.saveServerLocked(result.locked);
    await settingsStore.saveApiBaseUrl(result.url);
    apiClient.updateBaseUrl(result.url);
    await realtimeService.updateApiBaseUrl(result.url);
    if (!mounted) return;

    setState(() => _serverLocked = result.locked);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          result.locked
              ? 'Server dikunci ke endpoint default.'
              : 'Alamat server disimpan.',
        ),
      ),
    );
  }

  Future<void> _submit() async {
    FocusScope.of(context).unfocus();
    if (!_formKey.currentState!.validate()) return;

    final auth = context.read<AuthController>();
    final success = await auth.login(
      email: _emailController.text.trim(),
      password: _passwordController.text,
    );

    if (!mounted || success) return;

    final message = auth.errorMessage ?? 'Login gagal. Coba lagi.';
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthController>();
    final apiClient = context.read<ApiClient>();
    final theme = Theme.of(context);
    final isDark = context.isDarkMode;

    return Scaffold(
      body: Stack(
        children: [
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: isDark
                      ? const [
                          Color(0xFF1E1B16),
                          Color(0xFF171713),
                          Color(0xFF1A1E19),
                        ]
                      : const [
                          Color(0xFFF3EAE0),
                          Color(0xFFECE8E2),
                          Color(0xFFE7EBE2),
                        ],
                ),
              ),
            ),
          ),
          SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.lg,
                  vertical: AppSpacing.xl,
                ),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 440),
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(begin: 0, end: 1),
                    duration: const Duration(milliseconds: 360),
                    curve: Curves.easeOutCubic,
                    builder: (context, value, child) {
                      return Opacity(
                        opacity: value,
                        child: Transform.translate(
                          offset: Offset(0, (1 - value) * 14),
                          child: child,
                        ),
                      );
                    },
                    child: AutofillGroup(
                      child: Form(
                        key: _formKey,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _AuthTopBar(
                              showDemoBadge: _demoEnabled,
                              onDemoBadgeTap: () {
                                setState(() {
                                  _showDemoCredentials = !_showDemoCredentials;
                                });
                              },
                            ),
                            const SizedBox(height: AppSpacing.lg),
                            Text(
                              'FIRE FREE FOREST',
                              style: theme.textTheme.labelSmall?.copyWith(
                                letterSpacing: 2.2,
                                fontWeight: FontWeight.w700,
                                color: AppColors.primaryDark,
                              ),
                            ),
                            const SizedBox(height: AppSpacing.xs),
                            Text(
                              'Masuk ke pusat pemantauan',
                              style: theme.textTheme.headlineMedium,
                            ),
                            const SizedBox(height: AppSpacing.sm),
                            Text(
                              'Pantau kondisi hutan, status node, dan peringatan kebakaran dari satu tempat.',
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: context.appTextSecondary,
                              ),
                            ),
                            if (_demoEnabled) ...[
                              const SizedBox(height: AppSpacing.lg),
                              _DemoOpenBanner(
                                expanded: _showDemoCredentials,
                                isUsingDemoValues: _isUsingDemoValues,
                                onToggleExpand: () {
                                  setState(() {
                                    _showDemoCredentials =
                                        !_showDemoCredentials;
                                  });
                                },
                                onFillDemo: _fillDemoCredentials,
                                onClearForm: _clearCredentials,
                                onCopyEmail: () => _copyText(
                                  AppConfig.demoEmail,
                                  'Email demo',
                                ),
                                onCopyPassword: () => _copyText(
                                  AppConfig.demoPassword,
                                  'Kata sandi demo',
                                ),
                              ),
                            ],
                            const SizedBox(height: AppSpacing.lg),
                            SurfaceCard(
                              padding: const EdgeInsets.all(AppSpacing.lg),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Wrap(
                                    spacing: AppSpacing.sm,
                                    runSpacing: AppSpacing.xs,
                                    alignment: WrapAlignment.spaceBetween,
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    children: [
                                      Text(
                                        'Akun operator',
                                        style: theme.textTheme.titleMedium,
                                      ),
                                      _FormStateChip(
                                        isUsingDemo: _isUsingDemoValues,
                                        hasInput:
                                            _emailController.text
                                                .trim()
                                                .isNotEmpty ||
                                            _passwordController.text.isNotEmpty,
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: AppSpacing.xs),
                                  Text(
                                    'Gunakan email dan kata sandi yang terdaftar.',
                                    style: theme.textTheme.bodySmall,
                                  ),
                                  const SizedBox(height: AppSpacing.lg),
                                  TextFormField(
                                    controller: _emailController,
                                    keyboardType: TextInputType.emailAddress,
                                    textInputAction: TextInputAction.next,
                                    autofillHints: const [AutofillHints.email],
                                    onChanged: (_) {
                                      if (auth.errorMessage != null) {
                                        auth.clearError();
                                      }
                                    },
                                    decoration: InputDecoration(
                                      labelText: 'Email',
                                      hintText: 'nama@instansi.go.id',
                                      prefixIcon: const Icon(
                                        Icons.mail_outline_rounded,
                                      ),
                                      suffixIcon:
                                          _emailController.text.isNotEmpty
                                          ? IconButton(
                                              onPressed: () {
                                                _emailController.clear();
                                                if (auth.errorMessage != null) {
                                                  auth.clearError();
                                                }
                                              },
                                              tooltip: 'Hapus email',
                                              icon: const Icon(
                                                Icons.close_rounded,
                                                size: 18,
                                              ),
                                            )
                                          : null,
                                    ),
                                    validator: (value) {
                                      final text = value?.trim() ?? '';
                                      if (text.isEmpty) {
                                        return 'Email wajib diisi.';
                                      }
                                      if (!text.contains('@')) {
                                        return 'Format email belum valid.';
                                      }
                                      return null;
                                    },
                                  ),
                                  const SizedBox(height: AppSpacing.md),
                                  TextFormField(
                                    controller: _passwordController,
                                    obscureText: _obscurePassword,
                                    textInputAction: TextInputAction.done,
                                    autofillHints: const [
                                      AutofillHints.password,
                                    ],
                                    onChanged: (_) {
                                      if (auth.errorMessage != null) {
                                        auth.clearError();
                                      }
                                    },
                                    decoration: InputDecoration(
                                      labelText: 'Kata sandi',
                                      prefixIcon: const Icon(
                                        Icons.lock_outline_rounded,
                                      ),
                                      suffixIcon: IconButton(
                                        onPressed: () {
                                          setState(() {
                                            _obscurePassword =
                                                !_obscurePassword;
                                          });
                                        },
                                        tooltip: _obscurePassword
                                            ? 'Tampilkan kata sandi'
                                            : 'Sembunyikan kata sandi',
                                        icon: Icon(
                                          _obscurePassword
                                              ? Icons.visibility_outlined
                                              : Icons.visibility_off_outlined,
                                        ),
                                      ),
                                    ),
                                    validator: (value) {
                                      if (value == null || value.isEmpty) {
                                        return 'Kata sandi wajib diisi.';
                                      }
                                      if (value.length < 8) {
                                        return 'Kata sandi minimal 8 karakter.';
                                      }
                                      return null;
                                    },
                                    onFieldSubmitted: (_) {
                                      if (!auth.isLoading) {
                                        _submit();
                                      }
                                    },
                                  ),
                                  AnimatedSize(
                                    duration: const Duration(milliseconds: 220),
                                    curve: Curves.easeOutCubic,
                                    child: (auth.errorMessage != null &&
                                            !auth.isLoading)
                                        ? Padding(
                                            padding: const EdgeInsets.only(
                                              top: AppSpacing.md,
                                            ),
                                            child: Container(
                                              padding: const EdgeInsets.all(
                                                AppSpacing.md,
                                              ),
                                              decoration: BoxDecoration(
                                                color: context.appDangerSoft,
                                                borderRadius:
                                                    BorderRadius.circular(
                                                      AppSpacing.radiusSm,
                                                    ),
                                                border: Border.all(
                                                  color: AppColors.danger
                                                      .withValues(alpha: 0.35),
                                                ),
                                              ),
                                              child: Row(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                children: [
                                                  const Icon(
                                                    Icons.error_outline_rounded,
                                                    size: 18,
                                                    color: AppColors.danger,
                                                  ),
                                                  const SizedBox(
                                                    width: AppSpacing.sm,
                                                  ),
                                                  Expanded(
                                                    child: Text(
                                                      auth.errorMessage!,
                                                      style: theme
                                                          .textTheme
                                                          .bodySmall
                                                          ?.copyWith(
                                                            color: isDark
                                                                ? const Color(
                                                                    0xFFF5B7AD,
                                                                  )
                                                                : AppColors
                                                                      .primaryDark,
                                                            fontWeight:
                                                                FontWeight.w500,
                                                          ),
                                                    ),
                                                  ),
                                                  InkWell(
                                                    onTap: auth.clearError,
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                          12,
                                                        ),
                                                    child: const Padding(
                                                      padding: EdgeInsets.all(
                                                        2,
                                                      ),
                                                      child: Icon(
                                                        Icons.close_rounded,
                                                        size: 16,
                                                        color: AppColors.danger,
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          )
                                        : const SizedBox.shrink(),
                                  ),
                                  const SizedBox(height: AppSpacing.lg),
                                  FilledButton.icon(
                                    onPressed: auth.isLoading ? null : _submit,
                                    icon: auth.isLoading
                                        ? const SizedBox(
                                            width: 18,
                                            height: 18,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                              color: Colors.white,
                                            ),
                                          )
                                        : const Icon(
                                            Icons.login_rounded,
                                            size: 18,
                                          ),
                                    label: Text(
                                      auth.isLoading
                                          ? 'Memverifikasi...'
                                          : 'Masuk',
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: AppSpacing.md),
                            _ServerConnectionCard(
                              serverLabel: ServerConfig.displayLabel(
                                apiClient.baseUrl,
                              ),
                              locked: _serverLocked,
                              allowSwitch: AppConfig.allowServerSwitch,
                              onTap: AppConfig.allowServerSwitch
                                  ? _editServer
                                  : null,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _AuthTopBar extends StatelessWidget {
  const _AuthTopBar({
    required this.showDemoBadge,
    required this.onDemoBadgeTap,
  });

  final bool showDemoBadge;
  final VoidCallback onDemoBadgeTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        const AppLogo(size: 56),
        const SizedBox(width: AppSpacing.sm),
        if (showDemoBadge)
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  onTap: onDemoBadgeTap,
                  borderRadius: BorderRadius.circular(AppSpacing.radiusPill),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.sm,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: context.appWarningSoft,
                      borderRadius: BorderRadius.circular(
                        AppSpacing.radiusPill,
                      ),
                      border: Border.all(
                        color: AppColors.warning.withValues(alpha: 0.45),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: const BoxDecoration(
                            color: AppColors.primary,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            'DEMO VERSION · OPEN',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: AppColors.warning,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.5,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          )
        else
          const Spacer(),
        const ThemeQuickToggle(),
      ],
    );
  }
}

class _DemoOpenBanner extends StatelessWidget {
  const _DemoOpenBanner({
    required this.expanded,
    required this.isUsingDemoValues,
    required this.onToggleExpand,
    required this.onFillDemo,
    required this.onClearForm,
    required this.onCopyEmail,
    required this.onCopyPassword,
  });

  final bool expanded;
  final bool isUsingDemoValues;
  final VoidCallback onToggleExpand;
  final VoidCallback onFillDemo;
  final VoidCallback onClearForm;
  final VoidCallback onCopyEmail;
  final VoidCallback onCopyPassword;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return SurfaceCard(
      padding: const EdgeInsets.all(AppSpacing.md),
      color: context.appSurfaceAlt,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: onToggleExpand,
            borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: AppColors.primary.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
                  ),
                  child: const Icon(
                    Icons.verified_user_outlined,
                    size: 18,
                    color: AppColors.primary,
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: AppSpacing.xs,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            'Akses Demo Terbuka (Sementara)',
                            style: theme.textTheme.labelLarge,
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: context.appSuccessSoft,
                              borderRadius: BorderRadius.circular(
                                AppSpacing.radiusPill,
                              ),
                            ),
                            child: Text(
                              'Siap uji',
                              style: theme.textTheme.labelSmall?.copyWith(
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                color: AppColors.success,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Email & kata sandi admin demo sudah terisi otomatis. Anda tetap bisa menggantinya kapan saja.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: context.appTextSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                Icon(
                  expanded
                      ? Icons.keyboard_arrow_up_rounded
                      : Icons.keyboard_arrow_down_rounded,
                  color: context.appTextMuted,
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Wrap(
            spacing: AppSpacing.xs,
            runSpacing: AppSpacing.xs,
            children: [
              _DemoQuickChip(
                icon: isUsingDemoValues
                    ? Icons.cleaning_services_outlined
                    : Icons.bolt_rounded,
                iconColor: AppColors.primary,
                label: isUsingDemoValues ? 'Kosongkan form' : 'Isi akun demo',
                onTap: isUsingDemoValues ? onClearForm : onFillDemo,
              ),
              _DemoQuickChip(
                icon: expanded
                    ? Icons.visibility_off_outlined
                    : Icons.key_outlined,
                iconColor: context.appTextSecondary,
                label: expanded ? 'Sembunyikan info' : 'Lihat kredensial',
                onTap: onToggleExpand,
              ),
            ],
          ),
          AnimatedSize(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            child: expanded
                ? Padding(
                    padding: const EdgeInsets.only(top: AppSpacing.sm),
                    child: Container(
                      padding: const EdgeInsets.all(AppSpacing.sm),
                      decoration: BoxDecoration(
                        color: context.appSurface,
                        borderRadius: BorderRadius.circular(
                          AppSpacing.radiusSm,
                        ),
                        border: Border.all(color: context.appBorder),
                      ),
                      child: Column(
                        children: [
                          _DemoCredentialRow(
                            label: 'Email',
                            value: AppConfig.demoEmail,
                            onCopy: onCopyEmail,
                          ),
                          const Divider(height: 12),
                          _DemoCredentialRow(
                            label: 'Sandi',
                            value: AppConfig.demoPassword,
                            onCopy: onCopyPassword,
                          ),
                        ],
                      ),
                    ),
                  )
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }
}

class _DemoQuickChip extends StatelessWidget {
  const _DemoQuickChip({
    required this.icon,
    required this.iconColor,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final Color iconColor;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: context.appSurface,
      borderRadius: BorderRadius.circular(AppSpacing.radiusPill),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppSpacing.radiusPill),
        child: Container(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm + 2,
            vertical: 7,
          ),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppSpacing.radiusPill),
            border: Border.all(color: context.appBorder),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 15, color: iconColor),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: context.appTextPrimary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DemoCredentialRow extends StatelessWidget {
  const _DemoCredentialRow({
    required this.label,
    required this.value,
    required this.onCopy,
  });

  final String label;
  final String value;
  final VoidCallback onCopy;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        SizedBox(
          width: 44,
          child: Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: context.appTextMuted,
            ),
          ),
        ),
        Expanded(
          child: Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              fontFamily: 'monospace',
              fontWeight: FontWeight.w600,
              color: context.appTextPrimary,
            ),
          ),
        ),
        IconButton(
          onPressed: onCopy,
          tooltip: 'Salin $label',
          visualDensity: VisualDensity.compact,
          icon: const Icon(Icons.copy_rounded, size: 16),
        ),
      ],
    );
  }
}

class _FormStateChip extends StatelessWidget {
  const _FormStateChip({required this.isUsingDemo, required this.hasInput});

  final bool isUsingDemo;
  final bool hasInput;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final String label;
    final Color bg;
    final Color fg;

    if (isUsingDemo) {
      label = 'Akun demo aktif';
      bg = context.appSuccessSoft;
      fg = AppColors.success;
    } else if (hasInput) {
      label = 'Input kustom';
      bg = context.appInfoSoft;
      fg = AppColors.primaryDark;
    } else {
      label = 'Menunggu input';
      bg = theme.colorScheme.surfaceContainerHighest;
      fg = context.appTextSecondary;
    }

    return AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(AppSpacing.radiusPill),
      ),
      child: Text(
        label,
        style: theme.textTheme.labelSmall?.copyWith(
          fontSize: 10,
          fontWeight: FontWeight.w700,
          color: fg,
        ),
      ),
    );
  }
}

class _ServerConnectionCard extends StatelessWidget {
  const _ServerConnectionCard({
    required this.serverLabel,
    required this.locked,
    required this.allowSwitch,
    this.onTap,
  });

  final String serverLabel;
  final bool locked;
  final bool allowSwitch;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SurfaceCard(
      padding: EdgeInsets.zero,
      color: context.appSurfaceAlt,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.sm,
          ),
          child: Row(
            children: [
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: locked
                      ? AppColors.primary.withValues(alpha: 0.14)
                      : context.appSurface,
                  borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
                ),
                child: Icon(
                  locked ? Icons.lock_outline_rounded : Icons.lock_open_rounded,
                  size: 16,
                  color: locked ? AppColors.primary : context.appTextSecondary,
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          'Server',
                          style: theme.textTheme.labelMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: locked
                                ? AppColors.primary.withValues(alpha: 0.12)
                                : theme.colorScheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(
                              AppSpacing.radiusPill,
                            ),
                          ),
                          child: Text(
                            locked ? 'Terkunci' : 'Dapat diedit',
                            style: theme.textTheme.labelSmall?.copyWith(
                              fontSize: 10,
                              color: locked
                                  ? AppColors.primary
                                  : context.appTextSecondary,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      serverLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: context.appTextMuted,
                      ),
                    ),
                  ],
                ),
              ),
              if (allowSwitch)
                Icon(
                  Icons.tune_rounded,
                  size: 18,
                  color: context.appTextMuted,
                ),
            ],
          ),
        ),
      ),
    );
  }
}
