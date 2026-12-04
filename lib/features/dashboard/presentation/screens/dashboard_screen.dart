import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:go_router/go_router.dart';
import 'package:guardian/app/routes.dart';
import 'package:guardian/app/theme/app_theme.dart';
import 'package:guardian/core/providers/auth_provider.dart';
import 'package:guardian/core/providers/check_in_provider.dart';
import 'package:guardian/core/providers/contacts_provider.dart';
import 'package:guardian/core/providers/emergency_provider.dart';
import 'package:guardian/core/providers/safe_zone_provider.dart';
import 'package:guardian/core/providers/sos_settings_provider.dart';
import 'package:guardian/core/services/sos_service.dart';
import 'package:guardian/core/widgets/emergency_number_picker.dart';
import 'package:guardian/features/emergency/presentation/screens/offline_help_card.dart';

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
    final busySos = emergency.isActive ||
        emergency.state == SosState.countdown ||
        emergency.state == SosState.triggering;
    final contactSummary = contacts.isLoading
        ? 'Loading trusted contacts'
        : contacts.count == 0
            ? 'Add someone you trust'
            : '${contacts.count} saved contact${contacts.count == 1 ? '' : 's'}';
    final setupComplete =
        contacts.count > 0 && settings.emergencyNumber.isNotEmpty;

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
                Text(
                  name == null || name.isEmpty ? 'Hi there' : 'Hi, $name',
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 12),
                Card(
                  color:
                      busySos ? colors.errorContainer : colors.primaryContainer,
                  child: ListTile(
                    leading: Icon(
                      busySos
                          ? Icons.emergency_outlined
                          : Icons.shield_outlined,
                      color: busySos
                          ? colors.onErrorContainer
                          : colors.onPrimaryContainer,
                    ),
                    title: Text(
                      switch (emergency.state) {
                        SosState.countdown => 'SOS countdown in progress',
                        SosState.triggering => 'Starting SOS',
                        _ when emergency.isActive => 'SOS is active',
                        _ when contacts.isLoading =>
                          'Checking your safety setup',
                        _ when setupComplete =>
                          'Contacts and emergency number set',
                        _ => 'Review your safety setup',
                      },
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: busySos
                        ? openEmergency
                        : () => context.push(
                              settings.emergencyNumber.isEmpty
                                  ? Routes.sosSettings
                                  : Routes.contacts,
                            ),
                  ),
                ),
                const SizedBox(height: 10),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text('Emergency assistance',
                            style: theme.textTheme.labelLarge),
                        const SizedBox(height: 12),
                        Center(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: colors.errorContainer,
                            ),
                            child: Padding(
                              padding: const EdgeInsets.all(10),
                              child: FilledButton(
                                onPressed: openEmergency,
                                onLongPress: busySos
                                    ? null
                                    : () => ref
                                        .read(emergencyProvider.notifier)
                                        .startGestureCountdown(
                                            SosTriggerSource.button),
                                style: FilledButton.styleFrom(
                                  backgroundColor: AppColors.sos,
                                  foregroundColor: Colors.white,
                                  minimumSize: const Size.square(94),
                                  shape: const CircleBorder(),
                                  padding: const EdgeInsets.all(16),
                                ),
                                child: const Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.emergency_rounded, size: 25),
                                    SizedBox(height: 4),
                                    Text('SOS',
                                        style: TextStyle(
                                            fontWeight: FontWeight.w800)),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 10),
                        Text(
                          busySos
                              ? 'Open emergency controls'
                              : 'Press and hold for SOS',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.titleMedium,
                        ),
                        if (!busySos) ...[
                          const SizedBox(height: 4),
                          Text(
                            'Holding starts a countdown you can cancel. Tap for emergency controls.',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                        EmergencyDialerButton(
                            savedNumber: settings.emergencyNumber),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 10),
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
                _HomeAction(
                  icon: Icons.volunteer_activism_outlined,
                  title: 'Nearby Help',
                  detail: 'Volunteer or manage requests',
                  onTap: () => context.push(Routes.nearbyHelp),
                ),
                const SizedBox(height: 8),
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
                        Text('Safety readiness',
                            style: theme.textTheme.titleMedium),
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.call_outlined),
                          title: const Text('Emergency number'),
                          subtitle: Text(settings.emergencyNumber.isEmpty
                              ? 'Choose your local number'
                              : 'Number saved'),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => context.push(Routes.sosSettings),
                        ),
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.settings_outlined),
                          title: const Text('SOS settings'),
                          subtitle:
                              const Text('Review countdown and phone triggers'),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => context.push(Routes.sosSettings),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 10),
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
          padding: const EdgeInsets.all(14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              CircleAvatar(
                radius: 17,
                backgroundColor: colors.primaryContainer,
                foregroundColor: colors.onPrimaryContainer,
                child: Icon(icon, size: 18),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: theme.textTheme.titleSmall),
                    const SizedBox(height: 2),
                    Text(detail, style: theme.textTheme.bodySmall),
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
