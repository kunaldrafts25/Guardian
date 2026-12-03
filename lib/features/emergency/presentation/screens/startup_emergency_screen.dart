import 'package:flutter/material.dart';
import 'package:guardian/core/providers/sos_settings_provider.dart';
import 'package:guardian/core/widgets/emergency_number_picker.dart';
import 'offline_help_card.dart';

class StartupEmergencyScreen extends StatefulWidget {
  const StartupEmergencyScreen({
    super.key,
    this.preparing = false,
    required this.openDialer,
    this.onDialerActive,
    this.onRetry,
  });

  final bool preparing;
  final Future<bool> Function(String number) openDialer;
  final ValueChanged<bool>? onDialerActive;
  final VoidCallback? onRetry;

  @override
  State<StartupEmergencyScreen> createState() => _StartupEmergencyScreenState();
}

class _StartupEmergencyScreenState extends State<StartupEmergencyScreen> {
  late final Future<String> _savedNumber =
      SosSettingsNotifier.readEmergencyNumber();
  bool _dialing = false;

  Future<void> _dial(String savedNumber) async {
    if (_dialing) return;
    _dialing = true;
    final onActive = widget.onDialerActive;
    onActive?.call(true);
    try {
      await dialLocalEmergencyNumber(
        context,
        savedNumber: savedNumber,
        openDialer: widget.openDialer,
      );
    } finally {
      _dialing = false;
      onActive?.call(false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Emergency')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            Text(
                widget.preparing
                    ? 'Starting Guardian'
                    : 'Guardian could not start',
                style: Theme.of(context).textTheme.headlineSmall),
            const SizedBox(height: 12),
            const Text('Nearby Help and contact alerts are unavailable.'),
            const SizedBox(height: 24),
            FutureBuilder<String>(
              future: _savedNumber,
              builder: (context, snapshot) {
                final number = snapshot.data ?? '';
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (number.isEmpty)
                      FilledButton.icon(
                        onPressed: () => _dial(indiaEmergencyNumber),
                        icon: const Icon(Icons.call),
                        label: const Text('Call 112 (India)'),
                      ),
                    FilledButton.icon(
                      onPressed: () => _dial(number),
                      icon: const Icon(Icons.call),
                      label: Text(emergencyCallLabel(number)),
                    ),
                    if (number.isNotEmpty)
                      TextButton(
                        onPressed: () => _dial(''),
                        child: const Text('Use another local number'),
                      ),
                  ],
                );
              },
            ),
            if (widget.onRetry != null)
              OutlinedButton(
                onPressed: widget.onRetry,
                child: const Text('Retry startup'),
              ),
            TextButton(
              onPressed: () async {
                final onActive = widget.onDialerActive;
                onActive?.call(true);
                try {
                  await openOfflineHelpCard(context);
                } finally {
                  onActive?.call(false);
                }
              },
              child: const Text('Show this screen for help'),
            ),
          ],
        ),
      ),
    );
  }
}
