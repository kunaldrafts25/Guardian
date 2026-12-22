import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:go_router/go_router.dart';
import 'package:guardian/app/routes.dart';
import 'package:guardian/core/providers/auth_provider.dart';
import 'package:guardian/core/providers/check_in_provider.dart';
import 'package:guardian/core/providers/contacts_provider.dart';
import 'package:guardian/core/providers/emergency_provider.dart';
import 'package:guardian/core/providers/safe_zone_provider.dart';
import 'package:guardian/core/providers/sos_settings_provider.dart';
import 'package:guardian/core/services/sos_service.dart';
import 'package:guardian/core/widgets/emergency_number_picker.dart';
import 'package:guardian/features/emergency/presentation/screens/offline_help_card.dart';
import '../widgets/home_emergency_card.dart';
import '../widgets/home_recovery_review.dart';

class DashboardScreen extends ConsumerWidget {
  const DashboardScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(currentUserProvider);
    final name = user?.displayName?.trim();
    final contacts = ref.watch(contactsProvider);
    final emergency = ref.watch(emergencyProvider);
    final checkIn = ref.watch(checkInProvider);
    final settings = ref.watch(sosSettingsProvider);
    final zones = ref.watch(safeZoneProvider);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final incident = isHomeIncident(emergency.state);
    final contactSummary = contacts.isLoading
        ? 'Loading saved contacts'
        : contacts.errorMessage != null
            ? 'Could not verify saved contacts'
            : contacts.count == 0
                ? 'Add someone you trust'
                : '${contacts.count} saved contact${contacts.count == 1 ? '' : 's'}';

    void openEmergency() => context.push(Routes.emergency);

    return Scaffold(
      appBar: AppBar(
        centerTitle: false,
        title: Row(
          children: [
            SvgPicture.asset('assets/icons/app_icon.svg',
                width: 32, height: 32),
            const SizedBox(width: 9),
            const Flexible(child: Text('Guardian')),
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
                HomeEmergencyCard(
                  state: emergency.state,
                  countdownSeconds: emergency.countdownSeconds,
                  openControls: openEmergency,
                  startCountdown: () => ref
                      .read(emergencyProvider.notifier)
                      .startGestureCountdown(SosTriggerSource.button),
                  cancelCountdown:
                      ref.read(emergencyProvider.notifier).cancelCountdown,
                  dialer: EmergencyDialerButton(
                      savedNumber: settings.emergencyNumber),
                ),
                const SizedBox(height: 12),
                if (!incident && user != null)
                  HomeRecoveryReview(
                    key: ValueKey(user.uid),
                    owner: user.uid,
                    openReview: () async { await context.push(Routes.circle); },
                  ),
                if (incident)
                  const Text(
                    'Other tools are below. For this alert, use the emergency controls above.',
                  )
                else ...[
                  Text(
                    name == null || name.isEmpty
                        ? 'Your safety toolkit'
                        : 'Your safety toolkit, $name',
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Prepare for your journey, or ask someone you trust to check in.',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                _HomeAction(
                  icon: Icons.chat_outlined,
                  title: 'Stay with me',
                  detail: 'Ask someone in your Guardian Circle',
                  onTap: () => context.push(Routes.circle),
                ),
                const SizedBox(height: 8),
                _HomeAction(
                  icon: Icons.text_snippet_outlined,
                  title: 'Show this screen',
                  detail: 'Ask for help without speaking',
                  onTap: () => openOfflineHelpCard(context),
                ),
                const SizedBox(height: 10),
                LayoutBuilder(
                  builder: (context, constraints) {
                    final actions = [
                      _HomeAction(
                        icon: Icons.timer_outlined,
                        title: 'Safety check-in',
                        detail: checkIn.isOverdue
                            ? 'Check-in overdue'
                            : checkIn.isActive
                                ? 'Manage your timer'
                                : 'Set an arrival timer',
                        onTap: () => context.push(Routes.quickActions),
                      ),
                      _HomeAction(
                        icon: Icons.people_outline,
                        title: 'Emergency contacts',
                        detail: contactSummary,
                        onTap: () => context.push(Routes.contacts),
                      ),
                    ];

                    if (constraints.maxWidth < 340 ||
                        MediaQuery.textScalerOf(context).scale(16) > 19) {
                      return Column(
                        children: [
                          actions.first,
                          const SizedBox(height: 8),
                          actions.last
                        ],
                      );
                    }
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(child: actions.first),
                        const SizedBox(width: 8),
                        Expanded(child: actions.last),
                      ],
                    );
                  },
                ),
                const SizedBox(height: 10),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Saved setup',
                            style: theme.textTheme.titleMedium),
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.call_outlined),
                          title: const Text('Emergency number'),
                          subtitle: Text(settings.emergencyNumber.isEmpty
                              ? 'Choose your local number'
                              : 'Number saved; check it is local to you'),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => context.push(Routes.sosSettings),
                        ),
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.settings_outlined),
                          title: const Text('SOS settings'),
                          subtitle:
                              const Text('Review countdown, phone triggers and practice mode'),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => context.push(Routes.sosSettings),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                _HomeAction(
                  icon: Icons.volunteer_activism_outlined,
                  title: 'Nearby Help',
                  detail: 'Manage requests and volunteer preferences; availability varies',
                  onTap: () => context.push(Routes.nearbyHelp),
                ),
                const SizedBox(height: 8),
                _HomeAction(
                  icon: Icons.bookmark_border,
                  title: 'Saved places',
                  detail: zones.isLoading
                      ? 'Loading saved places'
                      : zones.zones.isEmpty
                          ? 'Add places you visit'
                          : zones.zones
                              .map((zone) => zone.name)
                              .take(2)
                              .join(' · '),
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
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    const borderRadius = BorderRadius.all(Radius.circular(16));
    return Card(
      margin: EdgeInsets.zero,
      child: InkWell(
        borderRadius: borderRadius,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              CircleAvatar(
                radius: 21,
                backgroundColor: colors.primaryContainer,
                foregroundColor: colors.onPrimaryContainer,
                child: Icon(icon, size: 21),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: theme.textTheme.titleMedium),
                    const SizedBox(height: 2),
                    Text(detail, style: theme.textTheme.bodyMedium),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
