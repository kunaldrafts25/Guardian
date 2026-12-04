/*
 * Guardian 2.0 - Women's Safety App
 * © 2025 All Rights Reserved - Kunal Singh
 * 
 * Settings Screen
 */

import 'package:flutter/material.dart';
import 'package:guardian/core/providers/emergency_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:guardian/app/theme/app_theme.dart';
import 'package:guardian/app/routes.dart';
import 'package:guardian/core/models/user_model.dart';
import 'package:guardian/core/providers/settings_provider.dart';
import 'package:guardian/core/providers/auth_provider.dart';
import 'package:guardian/core/widgets/privacy_policy_link.dart';
import 'package:package_info_plus/package_info_plus.dart';

final _appVersionProvider = FutureProvider.autoDispose<String?>((ref) async {
  try {
    final info =
        await PackageInfo.fromPlatform().timeout(const Duration(seconds: 5));
    final version = info.version.trim();
    return version.isEmpty ? null : version;
  } catch (_) {
    return null;
  }
});

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themeMode = ref.watch(themeModeProvider);
    final locationMode = ref.watch(locationModeProvider);
    final appVersion = ref.watch(_appVersionProvider).valueOrNull;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Settings'),
      ),
      body: ListView(
        children: [
          // Location Mode Section
          _SectionHeader(title: 'Privacy & Location'),
          Card(
            margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Column(
              children: [
                ListTile(
                  leading: Icon(Icons.location_off,
                      color: locationMode == LocationMode.ghost
                          ? AppColors.primary
                          : Colors.grey),
                  title: Text(LocationMode.ghost.label),
                  subtitle: Text(LocationMode.ghost.description),
                  trailing: Radio<LocationMode>(
                    value: LocationMode.ghost,
                    groupValue: locationMode,
                    onChanged: (value) => _setLocationMode(context, ref, value),
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: Icon(Icons.smart_toy,
                      color: locationMode == LocationMode.smart
                          ? AppColors.primary
                          : Colors.grey),
                  title: Text(LocationMode.smart.label),
                  subtitle: Text(LocationMode.smart.description),
                  trailing: Radio<LocationMode>(
                    value: LocationMode.smart,
                    groupValue: locationMode,
                    onChanged: (value) => _setLocationMode(context, ref, value),
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: Icon(Icons.shield,
                      color: locationMode == LocationMode.guardian
                          ? AppColors.primary
                          : Colors.grey),
                  title: Text(LocationMode.guardian.label),
                  subtitle: Text(LocationMode.guardian.description),
                  trailing: Radio<LocationMode>(
                    value: LocationMode.guardian,
                    groupValue: locationMode,
                    onChanged: (value) => _setLocationMode(context, ref, value),
                  ),
                ),
                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: Text(
                      'SOS, manual location actions, and Android hardware SOS use their own location controls.'),
                ),
              ],
            ),
          ),
          const Center(child: PrivacyPolicyLink()),

          // Appearance Section
          _SectionHeader(title: 'Appearance'),
          Card(
            margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: ListTile(
              leading: const Icon(Icons.brightness_6),
              title: const Text('Theme'),
              subtitle: Text(_getThemeName(themeMode)),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _showThemeDialog(context, ref, themeMode),
            ),
          ),

          // Safety Section
          _SectionHeader(title: 'Safety'),
          Card(
            margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.tune),
                  title: const Text('SOS settings'),
                  subtitle: const Text(
                      'Triggers, countdown, emergency number, and contact texts'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => context.push(Routes.sosSettings),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.place),
                  title: const Text('Safe Zones'),
                  subtitle: const Text('Manage your safe locations'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => context.push(Routes.safeZones),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.flash_on),
                  title: const Text('Quick Actions'),
                  subtitle: const Text('Fake call, check-in timer'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => context.push(Routes.quickActions),
                ),
              ],
            ),
          ),

          // Account Section
          _SectionHeader(title: 'Account'),
          Card(
            margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.help_outline),
                  title: const Text('Nearby Help'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => context.push(Routes.nearbyHelp),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.info_outline),
                  title: const Text('About Guardian'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => showDialog<void>(
                    context: context,
                    builder: (_) => Consumer(
                      builder: (context, ref, child) => AboutDialog(
                        applicationName: 'Guardian',
                        applicationVersion:
                            ref.watch(_appVersionProvider).valueOrNull,
                        children: const [
                          Text(
                              'Personal safety tools and nearby volunteer assistance.')
                        ],
                      ),
                    ),
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.delete_outline),
                  title: const Text('Delete Account'),
                  onTap: () => context.push(Routes.deleteAccount),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: Icon(Icons.logout, color: AppColors.error),
                  title: Text('Sign Out',
                      style: TextStyle(color: AppColors.error)),
                  onTap: () async {
                    final current = ref.read(emergencyProvider);
                    if (current.isActive ||
                        current.state == SosState.countdown ||
                        current.state == SosState.triggering ||
                        current.state == SosState.resolving) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                            content: Text(
                                'Close your active SOS before signing out.')),
                      );
                      return;
                    }
                    await ref.read(signOutProvider)();
                  },
                ),
              ],
            ),
          ),

          const SizedBox(height: 24),
          if (appVersion != null)
            Center(
              child: Text(
                'Guardian v$appVersion',
                style: Theme.of(context)
                    .textTheme
                    .bodySmall
                    ?.copyWith(color: Colors.grey),
              ),
            ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }

  Future<void> _setLocationMode(
      BuildContext context, WidgetRef ref, LocationMode? mode) async {
    if (mode == null) return;
    final saved =
        await ref.read(locationModeProvider.notifier).setLocationMode(mode);
    if (!saved && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not save the location mode.')),
      );
    }
  }

  String _getThemeName(ThemeMode mode) {
    switch (mode) {
      case ThemeMode.light:
        return 'Light';
      case ThemeMode.dark:
        return 'Dark';
      case ThemeMode.system:
        return 'System default';
    }
  }

  void _showThemeDialog(
      BuildContext context, WidgetRef ref, ThemeMode currentMode) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Choose Theme'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: ThemeMode.values.map((mode) {
            return RadioListTile<ThemeMode>(
              title: Text(_getThemeName(mode)),
              value: mode,
              groupValue: currentMode,
              onChanged: (value) {
                ref.read(themeModeProvider.notifier).setThemeMode(value!);
                Navigator.pop(context);
              },
            );
          }).toList(),
        ),
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  final String title;
  const _SectionHeader({required this.title});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 8),
      child: Text(
        title,
        style: Theme.of(context).textTheme.titleSmall?.copyWith(
              color: Colors.grey,
              fontWeight: FontWeight.bold,
            ),
      ),
    );
  }
}
