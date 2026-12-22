import 'package:flutter/material.dart';
import 'package:guardian/core/providers/emergency_provider.dart';

/// Device-local presentation only. No value implies dispatch, delivery, current
/// location, connection health, or that a contact has acknowledged an alert.
bool isHomeIncident(SosState state) => state != SosState.idle;

String homeEmergencyTitle(SosState state) => switch (state) {
      SosState.idle => 'Need help?',
      SosState.countdown => 'SOS countdown',
      SosState.triggering => 'Starting SOS',
      SosState.active => 'SOS is active on this device',
      SosState.responding => 'SOS is active on this device',
      SosState.resolving => 'Closing SOS',
      SosState.error => 'SOS needs attention',
    };

class HomeEmergencyCard extends StatelessWidget {
  const HomeEmergencyCard({
    super.key,
    required this.state,
    required this.countdownSeconds,
    required this.openControls,
    required this.startCountdown,
    required this.cancelCountdown,
    required this.dialer,
  });

  final SosState state;
  final int countdownSeconds;
  final VoidCallback openControls;
  final VoidCallback startCountdown;
  final VoidCallback cancelCountdown;

  /// Existing emergency dialer, injected so the card has no service side effects.
  final Widget dialer;

  static const _alertRed = Color(0xFFB42318);

  String get _detail => switch (state) {
        SosState.idle =>
          'Use SOS to alert your chosen contacts. For emergency services, use the phone dialer.',
        SosState.countdown => countdownSeconds > 0
            ? '$countdownSeconds seconds remaining. Cancel if you did not intend to start SOS.'
            : 'You can cancel while the countdown is active.',
        SosState.triggering =>
          'Guardian is preparing the alert. Delivery is not confirmed.',
        SosState.active || SosState.responding =>
          'Open emergency controls to review contact and location status.',
        SosState.resolving =>
          'Guardian is trying to close the alert. Check emergency controls for the result.',
        SosState.error =>
          'Guardian could not complete an SOS action. Check the details before retrying.',
      };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final incident = isHomeIncident(state);
    final noticeBackground =
        incident ? colors.errorContainer : colors.primaryContainer;
    final noticeForeground =
        incident ? colors.onErrorContainer : colors.onPrimaryContainer;
    final canStart = state == SosState.idle;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                color: noticeBackground,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    ExcludeSemantics(
                      child: Icon(
                        incident ? Icons.info_outline : Icons.shield_outlined,
                        color: noticeForeground,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Semantics(
                        header: true,
                        // Announce transitions, not every countdown second.
                        liveRegion: state != SosState.countdown,
                        child: Text(
                          homeEmergencyTitle(state),
                          style: theme.textTheme.titleMedium?.copyWith(
                            color: noticeForeground,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 10),
            Text(_detail, style: theme.textTheme.bodyMedium),
            const SizedBox(height: 12),
            if (state == SosState.countdown) ...[
              FilledButton(
                onPressed: cancelCountdown,
                style: FilledButton.styleFrom(
                  minimumSize: const Size(48, 56),
                  padding: const EdgeInsets.symmetric(
                      horizontal: 16, vertical: 12),
                ),
                child: const Text('Cancel countdown',
                    textAlign: TextAlign.center),
              ),
              const SizedBox(height: 8),
            ],
            FilledButton(
              key: const Key('home-sos-controls'),
              onPressed: openControls,
              onLongPress: canStart ? startCountdown : null,
              style: FilledButton.styleFrom(
                backgroundColor: _alertRed,
                foregroundColor: Colors.white,
                minimumSize: const Size(48, 60),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16)),
                padding: const EdgeInsets.symmetric(
                    horizontal: 16, vertical: 12),
                textStyle: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              child: Text(
                canStart ? 'SOS · Open controls' : 'Open emergency controls',
                textAlign: TextAlign.center,
              ),
            ),
            if (canStart) ...[
              const SizedBox(height: 8),
              Text(
                'Tap to open controls. Press and hold to start a cancelable countdown.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ],
            const SizedBox(height: 10),
            OutlinedButtonTheme(
              data: OutlinedButtonThemeData(
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(48, 54),
                  padding: const EdgeInsets.symmetric(
                      horizontal: 16, vertical: 12),
                  foregroundColor: colors.onSurface,
                ),
              ),
              child: dialer,
            ),
            const SizedBox(height: 6),
            Text(
              'Opens your phone dialer. Guardian does not dispatch emergency services.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
