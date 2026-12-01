import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:go_router/go_router.dart';

import '../../models/user.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/theme_controller.dart';
import '../../services/fcm_service.dart';
import '../../shared/widgets/surface_card.dart';
import '../../shared/widgets/app_header.dart';
import '../../state/auth_controller.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  FcmService? _maybeFcmService(BuildContext context) {
    try {
      return Provider.of<FcmService>(context, listen: false);
    } on ProviderNotFoundException {
      return null;
    }
  }

  Widget _buildNotificationTile(BuildContext context, FcmService? fcmService) {
    if (fcmService == null) {
      return ListTile(
        leading: Icon(
          Icons.notifications_none_rounded,
          color: context.appTextSecondary,
        ),
        title: const Text('Notifikasi peringatan'),
        subtitle: const Text('Token FCM didaftarkan otomatis setelah masuk.'),
        trailing: const Icon(
          Icons.check_circle_outline_rounded,
          color: AppColors.success,
          size: 20,
        ),
      );
    }

    return ValueListenableBuilder<FcmNotificationStatus>(
      valueListenable: fcmService.statusNotifier,
      builder: (context, status, _) {
        final permissionDenied =
            status.permissionGranted == false ||
            status.osNotificationsEnabled == false;
        final String subtitle;
        final IconData trailingIcon;
        final Color trailingColor;

        if (status.isReady) {
          subtitle = 'Izin aktif dan token FCM terdaftar di server.';
          trailingIcon = Icons.check_circle_outline_rounded;
          trailingColor = AppColors.success;
        } else if (permissionDenied) {
          subtitle =
              'Izin notifikasi belum aktif. Ketuk untuk mengaktifkan pop-up.';
          trailingIcon = Icons.notifications_off_outlined;
          trailingColor = AppColors.warning;
        } else if (status.lastError != null && status.lastError!.isNotEmpty) {
          subtitle =
              'Sinkronisasi token FCM gagal. Ketuk untuk coba lagi.';
          trailingIcon = Icons.error_outline_rounded;
          trailingColor = AppColors.danger;
        } else {
          subtitle =
              'Menunggu sinkronisasi token FCM. Ketuk untuk periksa ulang.';
          trailingIcon = Icons.sync_rounded;
          trailingColor = AppColors.warning;
        }

        return ListTile(
          leading: Icon(
            Icons.notifications_none_rounded,
            color: context.appTextSecondary,
          ),
          title: const Text('Notifikasi peringatan'),
          subtitle: Text(subtitle),
          trailing: Icon(trailingIcon, color: trailingColor, size: 20),
          onTap: status.isReady
              ? null
              : () => fcmService.requestPermissionsAndRefresh(),
        );
      },
    );
  }

  Future<void> _confirmLogout(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('Keluar dari aplikasi?'),
          content: const Text(
            'Anda perlu masuk kembali untuk memantau node dan menerima peringatan.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Batal'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Keluar'),
            ),
          ],
        );
      },
    );

    if (confirmed != true || !context.mounted) return;
    await context.read<AuthController>().logout();
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthController>();
    final user = auth.user;
    final theme = Theme.of(context);
    final themeController = context.watch<ThemeController>();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Pengaturan'),
        actions: const [
          Padding(
            padding: EdgeInsets.only(right: AppSpacing.sm),
            child: ThemeQuickToggle(),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.xl,
          AppSpacing.sm,
          AppSpacing.xl,
          AppSpacing.xxl,
        ),
        children: [
          SurfaceCard(
            child: Row(
              children: [
                Container(
                  width: 52,
                  height: 52,
                  decoration: const BoxDecoration(
                    color: AppColors.infoSoft,
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.person_outline_rounded,
                    color: AppColors.primaryDark,
                  ),
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        user?.displayName ?? 'Pengguna',
                        style: theme.textTheme.titleMedium,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        user?.email ?? '—',
                        style: theme.textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.sm,
                    vertical: AppSpacing.xs,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.successSoft,
                    borderRadius: BorderRadius.circular(AppSpacing.radiusPill),
                  ),
                  child: Text(
                    user?.role.label ?? '—',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: AppColors.success,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.xl),
          Text(
            'TAMPILAN',
            style: theme.textTheme.labelSmall?.copyWith(
              letterSpacing: 1.2,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          SurfaceCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Tema', style: theme.textTheme.titleMedium),
                const SizedBox(height: 4),
                Text(
                  'Sesuaikan tampilan aplikasi.',
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: AppSpacing.md),
                Row(
                  children: [
                    for (final option in [
                      (
                        AppThemeMode.system,
                        'Sistem',
                        Icons.brightness_auto_rounded,
                      ),
                      (AppThemeMode.light, 'Terang', Icons.light_mode_rounded),
                      (AppThemeMode.dark, 'Gelap', Icons.dark_mode_rounded),
                    ])
                      Expanded(
                        child: Padding(
                          padding: EdgeInsets.only(
                            right: option.$1 == AppThemeMode.dark ? 0 : 6,
                          ),
                          child: InkWell(
                            onTap: () => themeController.setMode(option.$1),
                            borderRadius: BorderRadius.circular(
                              AppSpacing.radiusMd,
                            ),
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 180),
                              height: 72,
                              decoration: BoxDecoration(
                                color: themeController.mode == option.$1
                                    ? AppColors.primary.withValues(alpha: 0.12)
                                    : theme.colorScheme.surfaceContainerHighest,
                                borderRadius: BorderRadius.circular(
                                  AppSpacing.radiusMd,
                                ),
                                border: Border.all(
                                  color: themeController.mode == option.$1
                                      ? AppColors.primary
                                      : context.appBorder,
                                ),
                              ),
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(
                                    option.$3,
                                    size: 20,
                                    color: themeController.mode == option.$1
                                        ? AppColors.primary
                                        : context.appTextSecondary,
                                  ),
                                  const SizedBox(height: 5),
                                  Text(
                                    option.$2,
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: themeController.mode == option.$1
                                          ? AppColors.primaryDark
                                          : context.appTextSecondary,
                                      fontWeight:
                                          themeController.mode == option.$1
                                          ? FontWeight.w700
                                          : FontWeight.w500,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.xl),
          Text(
            'SESI PERANGKAT',
            style: theme.textTheme.labelSmall?.copyWith(
              letterSpacing: 1.2,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          SurfaceCard(
            padding: EdgeInsets.zero,
            child: Material(
              type: MaterialType.transparency,
              child: Column(
                children: [
                  _buildNotificationTile(context, _maybeFcmService(context)),
                  const Divider(),
                  if (auth.user?.role == UserRole.admin)
                    ListTile(
                      leading: Icon(
                        Icons.manage_accounts_outlined,
                        color: context.appTextSecondary,
                      ),
                      title: const Text('Kelola pengguna'),
                      subtitle: const Text('Admin, petugas, dan viewer'),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => context.push('/settings/users'),
                    ),
                  if (auth.user?.role == UserRole.admin) const Divider(),
                  ListTile(
                    leading: const Icon(
                      Icons.logout_rounded,
                      color: AppColors.danger,
                    ),
                    title: Text(
                      'Keluar',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: AppColors.danger,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    subtitle: const Text(
                      'Hapus sesi dan token notifikasi dari perangkat ini.',
                    ),
                    onTap: auth.isLoading ? null : () => _confirmLogout(context),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.xl),
          Text(
            'Fire Free Forest · Sistem Peringatan Dini Kebakaran Hutan',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: context.appTextMuted,
            ),
          ),
        ],
      ),
    );
  }
}
