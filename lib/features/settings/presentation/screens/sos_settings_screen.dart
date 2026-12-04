/*
 * Guardian 2.0 - Women's Safety App
 * © 2025 All Rights Reserved - Kunal Singh
 * 
 * SOS Settings Screen - Configure SOS behavior
 */

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:guardian/app/theme/app_theme.dart';
import 'package:guardian/core/services/guardian_backend.dart';
import 'package:guardian/core/providers/sos_settings_provider.dart';
import 'package:guardian/core/providers/sos_trigger_provider.dart';
import 'package:guardian/core/services/sos_service.dart';
import 'package:guardian/core/widgets/emergency_number_picker.dart';

class SosSettingsScreen extends ConsumerWidget {
  const SosSettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(sosSettingsProvider);
    final triggerState = ref.watch(sosTriggerProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('SOS Settings'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // Shake Detection Section
          _buildSectionHeader(context, 'Trigger Methods'),
          Card(
            child: ListTile(
              leading: const Icon(Icons.touch_app_outlined),
              title: const Text('Practise SOS triggers'),
              subtitle: const Text(
                  'Try detection on this device without sending an SOS.'),
              onTap: () => _openPractice(context, ref),
            ),
          ),
          if (GuardianBackend.directDownload &&
              !kIsWeb &&
              defaultTargetPlatform == TargetPlatform.android)
            ListTile(
              leading: const Icon(Icons.phone_android),
              title: const Text('Power-button Emergency SOS'),
              subtitle: const Text(
                'Open Android Settings and search for Emergency SOS. Follow the setup on your phone to see which actions it supports.',
              ),
              trailing: const Icon(Icons.open_in_new),
              onTap: () async {
                final opened = await SosService.openAndroidSosSettings();
                if (!opened && context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                    content: Text(
                        'Open Android Settings and search for Emergency SOS.'),
                  ));
                }
              },
            ),
          if (!GuardianBackend.directDownload &&
              SosTriggerNotifier.supportsSensorTriggers)
            Card(
              child: Column(
                children: [
                  SwitchListTile(
                    title: const Text('Shake to SOS'),
                    subtitle: Text(
                      settings.shakeToSosEnabled &&
                              !triggerState.shakeDetectionActive
                          ? 'Waiting for motion sensor readings.'
                          : 'Shake three times within two seconds while Guardian is visible to start a cancellable countdown.',
                    ),
                    value: settings.shakeToSosEnabled,
                    onChanged: (value) {
                      ref
                          .read(sosSettingsProvider.notifier)
                          .setShakeToSosEnabled(value);
                    },
                    secondary: Icon(
                      Icons.vibration,
                      color: settings.shakeToSosEnabled
                          ? AppColors.primary
                          : Colors.grey,
                    ),
                  ),
                  SwitchListTile(
                    title: const Text('Loud sound SOS'),
                    subtitle: const Text(
                        'Listens for a loud scream or other sustained loud sound while Guardian is visible. Audio stays on this device.'),
                    value: triggerState.loudSoundActive,
                    onChanged: (enabled) async {
                      final changed = await ref
                          .read(sosTriggerProvider.notifier)
                          .setLoudSoundDetection(enabled);
                      if (!changed && context.mounted) {
                        ScaffoldMessenger.of(context)
                            .showSnackBar(const SnackBar(
                          content: Text(
                              'Could not start loud sound monitoring. Check microphone access.'),
                        ));
                      }
                    },
                  ),
                  SwitchListTile(
                    title: const Text('Phone drop SOS'),
                    subtitle: const Text(
                        'Starts a countdown after free fall and a hard impact while Guardian is visible.'),
                    value: triggerState.impactDetectionActive,
                    onChanged: ref
                        .read(sosTriggerProvider.notifier)
                        .setImpactDetection,
                  ),
                  if (SosSettingsNotifier.supportsHardwareSos) ...[
                    SwitchListTile(
                      title: const Text('Power-button SOS'),
                      subtitle: const Text(
                          'With monitoring on, switch the screen on or off three times quickly to send an SOS. Other wake and sleep actions can count too. Use SOS practice to test it.'),
                      value: settings.hardwareSosEnabled,
                      onChanged: (enabled) async {
                        final updated = await ref
                            .read(sosSettingsProvider.notifier)
                            .setHardwareSosEnabled(enabled);
                        if (!updated && context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                                content: Text(enabled
                                    ? 'Could not enable monitoring. Allow location access and try again.'
                                    : 'Could not confirm that monitoring stopped. Try again.')),
                          );
                        }
                      },
                    ),
                    if (SosService.supportsAutomaticSms)
                      ListTile(
                        title: const Text('Enable automatic contact SMS'),
                        subtitle: const Text(
                            'Grant SMS permission and choose a default SMS SIM in Android settings.'),
                        onTap: () async {
                          final result = await Permission.sms.request();
                          if (!context.mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                            content: Text(result.isGranted
                                ? 'SMS permission granted.'
                                : 'SMS permission is unavailable. You can still open a text manually.'),
                          ));
                        },
                      ),
                  ],
                ],
              ),
            ),

          const SizedBox(height: 24),

          // Countdown Section
          _buildSectionHeader(context, 'Countdown Timer'),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Hold duration before SOS triggers',
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: Colors.grey[600],
                        ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: SosSettings.countdownOptions.map((seconds) {
                      final isSelected = settings.countdownSeconds == seconds;
                      return ChoiceChip(
                        label: Text('$seconds sec'),
                        selected: isSelected,
                        onSelected: (selected) {
                          if (selected) {
                            ref
                                .read(sosSettingsProvider.notifier)
                                .setCountdownSeconds(seconds);
                          }
                        },
                        selectedColor: Color.fromRGBO(
                            AppColors.primary.r.toInt(),
                            AppColors.primary.g.toInt(),
                            AppColors.primary.b.toInt(),
                            0.2),
                        labelStyle: TextStyle(
                          color: isSelected ? AppColors.primary : null,
                          fontWeight: isSelected ? FontWeight.bold : null,
                        ),
                      );
                    }).toList(),
                  ),
                ],
              ),
            ),
          ),

          const SizedBox(height: 24),

          // Feedback Section
          _buildSectionHeader(context, 'Feedback'),
          Card(
            child: Column(
              children: [
                SwitchListTile(
                  title: const Text('Sound'),
                  subtitle: const Text('Play sound during countdown'),
                  value: settings.soundEnabled,
                  onChanged: (value) {
                    ref
                        .read(sosSettingsProvider.notifier)
                        .setSoundEnabled(value);
                  },
                  secondary: Icon(
                    settings.soundEnabled ? Icons.volume_up : Icons.volume_off,
                    color:
                        settings.soundEnabled ? AppColors.primary : Colors.grey,
                  ),
                ),
                const Divider(height: 1),
                SwitchListTile(
                  title: const Text('Vibration'),
                  subtitle: const Text('Haptic feedback during countdown'),
                  value: settings.vibrationEnabled,
                  onChanged: (value) {
                    ref
                        .read(sosSettingsProvider.notifier)
                        .setVibrationEnabled(value);
                  },
                  secondary: Icon(
                    Icons.vibration,
                    color: settings.vibrationEnabled
                        ? AppColors.primary
                        : Colors.grey,
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 24),

          // Custom Message Section
          _buildSectionHeader(context, 'Custom Message'),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Add a custom message to your SOS alerts',
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: Colors.grey[600],
                        ),
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    initialValue: settings.customMessage,
                    decoration: InputDecoration(
                      hintText: 'e.g., I have a medical condition...',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                    maxLines: 3,
                    maxLength: 200,
                    onChanged: (value) {
                      ref
                          .read(sosSettingsProvider.notifier)
                          .setCustomMessage(value);
                    },
                  ),
                ],
              ),
            ),
          ),

          const SizedBox(height: 24),

          // Emergency Services Section
          _buildSectionHeader(context, 'Emergency Services'),
          Card(
            child: Column(
              children: [
                ListTile(
                  title: const Text('Local emergency number'),
                  subtitle: Text(settings.emergencyNumber.isEmpty
                      ? 'Choose the number for where you are now.'
                      : '${settings.emergencyNumber} ? Update when you travel'),
                  trailing: const Icon(Icons.edit_outlined),
                  onTap: () async {
                    final notifier = ref.read(sosSettingsProvider.notifier);
                    final number = await pickEmergencyNumber(context,
                        confirmLabel: 'Save number');
                    if (context.mounted && number != null) {
                      final saved = await notifier.setEmergencyNumber(number);
                      if (!saved && context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content:
                                Text('Could not save the number. Try again.'),
                          ),
                        );
                      }
                    }
                  },
                ),
                if (!GuardianBackend.directDownload) const Divider(height: 1),
                if (!GuardianBackend.directDownload)
                  SwitchListTile(
                    title: const Text('Open dialer after SOS'),
                    subtitle: Text(settings.emergencyNumber.isEmpty
                        ? 'Set a local emergency number to enable this.'
                        : 'Opens ${settings.emergencyNumber} in your phone app. Confirm the call there.'),
                    value: settings.autoCallEmergency,
                    onChanged: settings.emergencyNumber.isEmpty
                        ? null
                        : ref
                            .read(sosSettingsProvider.notifier)
                            .setAutoCallEmergency,
                  ),
              ],
            ),
          ),

          const SizedBox(height: 32),

          // Reset Button
          OutlinedButton.icon(
            onPressed: () => _showResetDialog(context, ref),
            icon: const Icon(Icons.restore),
            label: const Text('Reset to Defaults'),
            style: OutlinedButton.styleFrom(
              foregroundColor: Colors.grey[600],
              side: BorderSide(color: Colors.grey[400]!),
            ),
          ),

          const SizedBox(height: 24),
        ],
      ),
    );
  }

  Future<void> _openPractice(BuildContext context, WidgetRef ref) async {
    final notifier = ref.read(sosTriggerProvider.notifier);
    if (!notifier.beginPractice()) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Finish or cancel the current SOS before practising.'),
      ));
      return;
    }
    try {
      await showDialog<void>(
        context: context,
        builder: (context) => Consumer(builder: (context, ref, _) {
          final practice = ref.watch(sosTriggerProvider);
          final result = switch (practice.practiceSignal) {
            SosTriggerSource.tripleTap => 'Three taps detected',
            SosTriggerSource.loudSound => 'Loud sound detected',
            SosTriggerSource.impact => 'Phone drop detected',
            SosTriggerSource.hardware => 'Power-button gesture detected',
            SosTriggerSource.shake => 'Shake detected',
            SosTriggerSource.button => 'SOS gesture detected',
            _ => practice.tapCount > 0
                ? '${practice.tapCount} of 3 taps'
                : 'Waiting for a practice gesture',
          };
          return AlertDialog(
            title: const Text('SOS practice'),
            scrollable: true,
            content: practice.practiceActive
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Text(
                          'Gestures in this session show a result on this device without contacting anyone. Exit practice to use gestures for a real SOS.'),
                      const SizedBox(height: 12),
                      FilledButton.tonal(
                        onPressed: () =>
                            notifier.registerTap(practiceOnly: true),
                        child: const Text('Tap three times to test'),
                      ),
                      if (SosTriggerNotifier.supportsSensorTriggers) ...[
                        if (practice.shakeDetectionActive)
                          const Text(
                              'Shake the phone three times within two seconds.'),
                        const Text(
                            'Microphone and drop monitoring turn off when practice ends.'),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('Test loud sound'),
                          value: practice.loudSoundActive,
                          onChanged: (enabled) async {
                            final success =
                                await notifier.setLoudSoundDetection(enabled);
                            if (!success && context.mounted) {
                              ScaffoldMessenger.of(context)
                                  .showSnackBar(const SnackBar(
                                content: Text(
                                    'Check microphone access and try again.'),
                              ));
                            }
                          },
                        ),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('Test phone-drop detection'),
                          subtitle: const Text('Use a protected test fixture.'),
                          value: practice.impactDetectionActive,
                          onChanged: notifier.setImpactDetection,
                        ),
                      ],
                      const SizedBox(height: 8),
                      Semantics(liveRegion: true, child: Text(result)),
                    ],
                  )
                : const Text('Practice has ended.'),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Exit practice'),
              ),
            ],
          );
        }),
      );
    } finally {
      notifier.endPractice();
    }
  }

  Widget _buildSectionHeader(BuildContext context, String title) {
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 8),
      child: Text(
        title,
        style: Theme.of(context).textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.bold,
              color: AppColors.primary,
            ),
      ),
    );
  }

  void _showResetDialog(BuildContext context, WidgetRef ref) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Reset Settings'),
        content: const Text(
            'Are you sure you want to reset all SOS settings to their default values?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () {
              ref.read(sosSettingsProvider.notifier).resetToDefaults();
              Navigator.pop(context);
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Settings reset to defaults')),
              );
            },
            child: const Text('Reset'),
          ),
        ],
      ),
    );
  }
}
