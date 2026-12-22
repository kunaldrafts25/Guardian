import 'package:flutter/material.dart';

/// Legacy reusable preference card. The toggle alone does not measure GPS,
/// battery, alert-delivery, or monitoring health.
class SafetyStatusCard extends StatelessWidget {
  final bool isSafetyModeEnabled;
  final Function(bool) onToggleSafetyMode;

  const SafetyStatusCard({
    super.key,
    required this.isSafetyModeEnabled,
    required this.onToggleSafetyMode,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: SwitchListTile(
          title: const Text('Safety mode preference'),
          subtitle: Text(
            isSafetyModeEnabled
                ? 'Enabled. This does not confirm active location sharing.'
                : 'Disabled.',
          ),
          value: isSafetyModeEnabled,
          onChanged: onToggleSafetyMode,
          secondary: const Icon(Icons.shield_outlined),
        ),
      ),
    );
  }
}
