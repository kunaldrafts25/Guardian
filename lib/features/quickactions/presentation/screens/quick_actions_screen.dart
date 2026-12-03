/*
 * Guardian 2.0 - Women's Safety App
 * © 2025 All Rights Reserved - Kunal Singh
 * 
 * Quick Actions Screen - Quick access to safety features
 */

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:guardian/app/routes.dart';
import 'package:guardian/core/providers/sos_settings_provider.dart';
import 'package:guardian/core/widgets/emergency_number_picker.dart';
import 'package:guardian/core/providers/sos_trigger_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:guardian/app/theme/app_theme.dart';
import 'package:guardian/core/services/fake_call_service.dart';
import 'package:guardian/core/services/guardian_backend.dart';
import 'package:guardian/core/providers/check_in_provider.dart';
import 'package:guardian/core/providers/emergency_provider.dart';
import 'package:guardian/features/fakecall/presentation/screens/fake_call_screen.dart';

class QuickActionsScreen extends ConsumerWidget {
  const QuickActionsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final checkInState = ref.watch(checkInProvider);
    final number = ref.watch(
        sosSettingsProvider.select((settings) => settings.emergencyNumber));

    return Scaffold(
      appBar: AppBar(
        title: const Text('Quick Actions'),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            EmergencyDialerButton(savedNumber: number),
            ListTile(
              leading: const Icon(Icons.timer_outlined),
              title: const Text('Safety Trip'),
              onTap: () => context.push('${Routes.circle}?kind=trip'),
            ),
            ListTile(
              leading: const Icon(Icons.fact_check_outlined),
              title: const Text('Practice alert'),
              onTap: () => context.push('${Routes.circle}?kind=practice'),
            ),
            const SizedBox(height: 16),
            // Active check-in banner
            if (checkInState.isActive) ...[
              _buildCheckInBanner(context, ref, checkInState),
              const SizedBox(height: 24),
            ],

            // Check-In Timer Section
            Text(
              'Check-In Timer',
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
            ),
            const SizedBox(height: 8),
            Text(
              supportsAutomaticCheckInSms
                  ? 'With SMS permission, Guardian tries to text your trusted contacts five minutes after a missed check-in while the app is running.'
                  : 'Set a timer to check in when you arrive. This build does not send automatic check-in texts.',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Colors.grey,
                  ),
            ),
            const SizedBox(height: 12),
            _buildCheckInSection(context, ref, checkInState),
            if (checkInState.notificationStatus != null)
              Text(checkInState.notificationStatus!),

            const SizedBox(height: 24),
            ExpansionTile(
              leading: const Icon(Icons.phone_in_talk_outlined),
              title: const Text('Simulated call'),
              subtitle: const Text('Runs while Guardian is open'),
              children: [_buildFakeCallSection(context)],
            ),

            if (!GuardianBackend.directDownload &&
                SosTriggerNotifier.supportsSensorTriggers) ...[
              const SizedBox(height: 32),
              _buildShakeSection(ref),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildCheckInBanner(
      BuildContext context, WidgetRef ref, CheckInState state) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: state.isOverdue
            ? AppColors.error.withOpacity(0.1)
            : AppColors.primary.withOpacity(0.1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: state.isOverdue ? AppColors.error : AppColors.primary,
        ),
      ),
      child: Column(
        children: [
          Row(
            children: [
              Icon(
                state.isOverdue ? Icons.warning : Icons.timer,
                color: state.isOverdue ? AppColors.error : AppColors.primary,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      state.isOverdue ? 'Check-In Overdue!' : 'Check-In Active',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        color: state.isOverdue
                            ? AppColors.error
                            : AppColors.primary,
                      ),
                    ),
                    Text(
                      state.isOverdue
                          ? '${state.overdueMinutes} minutes overdue'
                          : '${state.remainingTimeFormatted} remaining',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () =>
                      ref.read(checkInProvider.notifier).cancelTimer(),
                  child: const Text('Cancel'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: ElevatedButton(
                  onPressed: () => ref.read(checkInProvider.notifier).checkIn(),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.success,
                  ),
                  child: const Text('I\'m Safe'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildFakeCallSection(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            // Preset callers
            ...FakeCaller.presets.map((caller) => ListTile(
                  leading: CircleAvatar(
                    backgroundColor: AppColors.secondary.withOpacity(0.2),
                    child: Text(caller.name[0]),
                  ),
                  title: Text(caller.name),
                  subtitle: Text(caller.number),
                  trailing: PopupMenuButton<Duration>(
                    icon: const Icon(Icons.schedule),
                    onSelected: (delay) {
                      final navigator =
                          Navigator.of(context, rootNavigator: true);
                      final providers =
                          ProviderScope.containerOf(context, listen: false);
                      FakeCallService.scheduleCall(
                        caller: caller,
                        delay: delay,
                        onRing: () {
                          if (!navigator.mounted ||
                              WidgetsBinding.instance.lifecycleState !=
                                  AppLifecycleState.resumed ||
                              providers.read(emergencyProvider).state !=
                                  SosState.idle) {
                            FakeCallService.endCall();
                            return;
                          }
                          navigator.push(MaterialPageRoute<void>(
                            builder: (_) => FakeCallScreen(caller: caller),
                          ));
                        },
                      );
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                              'Call from ${caller.name} in ${FakeCallService.formatDelay(delay)}'),
                          action: SnackBarAction(
                              label: 'Cancel',
                              onPressed: FakeCallService.cancelScheduledCall),
                        ),
                      );
                    },
                    itemBuilder: (_) => FakeCallService.delayOptions
                        .map(
                          (delay) => PopupMenuItem(
                            value: delay,
                            child: Text(
                                'In ${FakeCallService.formatDelay(delay)}'),
                          ),
                        )
                        .toList(),
                  ),
                )),
          ],
        ),
      ),
    );
  }

  Widget _buildCheckInSection(
      BuildContext context, WidgetRef ref, CheckInState state) {
    if (state.isActive) {
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            children: [
              const Icon(Icons.timer, size: 48, color: AppColors.primary),
              const SizedBox(height: 8),
              Text(
                state.remainingTimeFormatted,
                style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
              ),
              if (state.destination != null) ...[
                const SizedBox(height: 4),
                Text('To: ${state.destination}'),
              ],
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: state.canExtend
                          ? () => ref
                              .read(checkInProvider.notifier)
                              .extendTimer(const Duration(minutes: 15))
                          : null,
                      child: const Text('+15 min'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: () =>
                          ref.read(checkInProvider.notifier).checkIn(),
                      child: const Text('Check In'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            const Text('How long until you arrive?'),
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: CheckInPresets.durations
                  .map(
                    (duration) => ActionChip(
                      label: Text(CheckInPresets.formatDuration(duration)),
                      onPressed: () {
                        ref.read(checkInProvider.notifier).startTimer(
                              duration: duration,
                            );
                      },
                    ),
                  )
                  .toList(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildShakeSection(WidgetRef ref) {
    final enabled = ref.watch(shakeToSosEnabledProvider);
    final receivingMotion = ref.watch(
        sosTriggerProvider.select((state) => state.shakeDetectionActive));
    return Card(
      child: SwitchListTile(
        secondary: const Icon(Icons.vibration, color: AppColors.warning),
        title: const Text('Shake to SOS'),
        subtitle: Text(enabled && !receivingMotion
            ? 'Waiting for motion sensor readings.'
            : 'Shake three times within two seconds while Guardian is visible to start a cancellable countdown.'),
        value: enabled,
        onChanged: ref.read(sosSettingsProvider.notifier).setShakeToSosEnabled,
      ),
    );
  }
}
