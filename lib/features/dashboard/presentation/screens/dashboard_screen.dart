/*
 * Guardian 2.0 - Women's Safety App
 * © 2025 All Rights Reserved - Kunal Singh
 */

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../app/routes.dart';
import '../../../../app/theme/app_theme.dart';
import '../../../../core/providers/auth_provider.dart';
import '../../../../core/providers/check_in_provider.dart';
import '../../../../core/providers/contacts_provider.dart';
import '../../../../core/providers/emergency_provider.dart';
import '../../../../core/services/sos_service.dart';

class DashboardScreen extends ConsumerWidget {
  const DashboardScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final name = ref.watch(currentUserProvider)?.displayName?.trim();
    final contacts = ref.watch(contactsProvider);
    final emergency = ref.watch(emergencyProvider);
    final checkIn = ref.watch(checkInProvider);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final countdown = emergency.state == SosState.countdown;
    final showingSos = countdown || emergency.isActive;
    final contactSummary = contacts.isLoading
        ? 'Loading trusted contacts'
        : contacts.count == 0
            ? 'Add someone you trust'
            : '${contacts.count} saved contact${contacts.count == 1 ? '' : 's'}';

    void openEmergency() => context.push(Routes.emergency);

    return Scaffold(
      appBar: AppBar(
        centerTitle: false,
        title: Row(
          children: [
            Icon(Icons.shield_outlined, color: colors.primary),
            const SizedBox(width: 10),
            const Text('Guardian'),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Profile',
            icon: const Icon(Icons.account_circle_outlined),
            onPressed: () => context.push(Routes.profile),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 620),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
              children: [
                Text(
                  name == null || name.isEmpty ? 'Hi there' : 'Hi, $name',
                  style: theme.textTheme.headlineSmall
                      ?.copyWith(fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 12),
                Card(
                  color: showingSos
                      ? colors.errorContainer
                      : colors.primaryContainer,
                  child: ListTile(
                    leading: Icon(
                      showingSos
                          ? Icons.emergency_rounded
                          : Icons.shield_outlined,
                      color: showingSos
                          ? colors.onErrorContainer
                          : colors.onPrimaryContainer,
                    ),
                    title: Text(
                      countdown
                          ? 'SOS countdown in progress'
                          : emergency.isActive
                              ? 'SOS is active'
                              : 'Trusted Circle',
                    ),
                    subtitle: Text(showingSos
                        ? 'Open emergency controls'
                        : contactSummary),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: showingSos
                        ? openEmergency
                        : () => context.push(Routes.contacts),
                  ),
                ),
                const SizedBox(height: 8),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      children: [
                        FilledButton(
                          onPressed: openEmergency,
                          onLongPress: showingSos
                              ? null
                              : () => ref
                                  .read(emergencyProvider.notifier)
                                  .startGestureCountdown(
                                      SosTriggerSource.button),
                          style: FilledButton.styleFrom(
                            backgroundColor: AppColors.sos,
                            foregroundColor: Colors.white,
                            minimumSize: const Size.square(96),
                            shape: const CircleBorder(),
                            padding: const EdgeInsets.all(16),
                          ),
                          child: const Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.emergency_rounded, size: 25),
                              SizedBox(height: 4),
                              Text('SOS',
                                  style:
                                      TextStyle(fontWeight: FontWeight.w800)),
                            ],
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          showingSos
                              ? 'Tap to open emergency controls'
                              : 'Hold to start a countdown. Tap for emergency controls.',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                _HomeAction(
                  icon: Icons.volunteer_activism_outlined,
                  title: 'Nearby Help',
                  detail: 'Volunteer or manage requests',
                  onTap: () => context.push(Routes.nearbyHelp),
                ),
                _HomeAction(
                  icon: Icons.timer_outlined,
                  title: 'Safety check-in',
                  detail: checkIn.isOverdue
                      ? 'Check-in overdue'
                      : checkIn.isActive
                          ? 'Manage your active timer'
                          : 'Set an arrival timer',
                  onTap: () => context.push(Routes.quickActions),
                ),
                _HomeAction(
                  icon: Icons.bookmark_border,
                  title: 'Saved places',
                  detail: 'Manage your saved zones',
                  onTap: () => context.push(Routes.safeZones),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _HomeAction extends StatelessWidget {
  const _HomeAction({
    required this.icon,
    required this.title,
    required this.detail,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String detail;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Card(
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: colors.primaryContainer,
          foregroundColor: colors.onPrimaryContainer,
          child: Icon(icon, size: 20),
        ),
        title: Text(title),
        subtitle: Text(detail),
        trailing: const Icon(Icons.chevron_right),
        onTap: onTap,
      ),
    );
  }
}
