import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../shared/widgets/app_logo.dart';
import '../../shared/widgets/surface_card.dart';
import '../../state/auth_controller.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _formKey = GlobalKey<FormState>();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();

  bool _obscurePassword = true;

  @override
  void initState() {
    super.initState();
    _emailController.addListener(_onEmailChanged);
  }

  void _onEmailChanged() {
    if (!mounted) return;
    setState(() {});
  }

  @override
  void dispose() {
    _emailController.removeListener(_onEmailChanged);
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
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
                    child: Form(
                      key: _formKey,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const Align(
                            alignment: Alignment.centerLeft,
                            child: AppLogo(size: 56),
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
                          const SizedBox(height: AppSpacing.lg),
                          SurfaceCard(
                            padding: const EdgeInsets.all(AppSpacing.lg),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Text(
                                  'Akun operator',
                                  style: theme.textTheme.titleMedium,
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
                                    suffixIcon: _emailController.text.isNotEmpty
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
                                          _obscurePassword = !_obscurePassword;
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
                                  child:
                                      (auth.errorMessage != null &&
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
                                                      BorderRadius.circular(12),
                                                  child: const Padding(
                                                    padding: EdgeInsets.all(2),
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
                        ],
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
