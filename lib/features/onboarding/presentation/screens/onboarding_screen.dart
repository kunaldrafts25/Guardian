import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:go_router/go_router.dart';
import 'package:guardian/app/routes.dart';
import 'package:guardian/core/widgets/privacy_policy_link.dart';
import 'package:shared_preferences/shared_preferences.dart';

class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({super.key});

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  static const _steps = ['Get started', 'Nearby Help', 'Safety and privacy'];
  int _step = 0;
  bool _acknowledged = false;
  bool _saving = false;

  bool get _lastStep => _step == _steps.length - 1;

  Future<void> _completeOnboarding() async {
    if (!_acknowledged || _saving) return;
    setState(() => _saving = true);
    try {
      final preferences = await SharedPreferences.getInstance();
      if (!await preferences.setBool('onboarding_complete', true)) {
        throw StateError('Could not save onboarding');
      }
      if (mounted) context.go(Routes.login);
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not finish setup. Try again.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final copy = switch (_step) {
      0 => (
          'Feel more prepared',
          'Set up the people and tools you want to reach in an emergency.',
        ),
      1 => (
          'Ask someone nearby for help',
          'Nearby Help is available during approved staffed pilots.',
        ),
      _ => (
          'Know what Guardian can do',
          'Review how to reach help, what affects delivery, and when location is shared.',
        ),
    };

    return Scaffold(
      appBar: AppBar(
        leading: _step == 0
            ? null
            : IconButton(
                tooltip: 'Back',
                onPressed: _saving ? null : () => setState(() => _step--),
                icon: const BackButtonIcon(),
              ),
        automaticallyImplyLeading: false,
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SvgPicture.asset('assets/icons/app_icon.svg',
                width: 30, height: 30),
            const SizedBox(width: 8),
            const Flexible(child: Text('Guardian')),
          ],
        ),
        actions: [
          if (!_lastStep)
            TextButton(
              onPressed: () => setState(() => _step = _steps.length - 1),
              child: const Text('Safety limits'),
            ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: ListView(
            key: ValueKey(_step),
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
            children: [
              Row(
                children: [
                  Expanded(
                      child: Text('Step ${_step + 1} of ${_steps.length}')),
                  Expanded(
                    child: Text(
                      _steps[_step],
                      textAlign: TextAlign.end,
                      style: theme.textTheme.labelLarge,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: LinearProgressIndicator(
                  value: (_step + 1) / _steps.length,
                  minHeight: 6,
                  semanticsLabel: 'Onboarding progress',
                ),
              ),
              const SizedBox(height: 26),
              Text(copy.$1, style: theme.textTheme.headlineMedium),
              const SizedBox(height: 10),
              Text(
                copy.$2,
                style: theme.textTheme.bodyLarge?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 20),
              if (_step == 0) ...const [
                _SafetyCard(
                  icon: Icons.people_outline,
                  title: 'Trusted Circle',
                  detail:
                      'Save people you trust and prepare an SOS text when you need to reach them.',
                ),
                _SafetyCard(
                  icon: Icons.timer_outlined,
                  title: 'Safety check-in',
                  detail: 'Set a timer and check in when you arrive.',
                ),
              ],
              if (_step == 1) ...const [
                _SafetyCard(
                  icon: Icons.volunteer_activism_outlined,
                  title: 'Approved responders',
                  detail:
                      'Responders can accept during an active partner shift. Use Circle or the emergency dialer when nobody responds.',
                ),
                _SafetyCard(
                  icon: Icons.location_on_outlined,
                  title: 'Approximate area',
                  detail:
                      'Nearby responders can see only the approximate area of your request.',
                ),
              ],
              if (_lastStep) ...[
                const _SafetyCard(
                  icon: Icons.call_outlined,
                  title: 'Call emergency services directly',
                  detail:
                      'Use the emergency dialer when you need police, fire, or medical help.',
                ),
                const _SafetyCard(
                  icon: Icons.signal_cellular_alt,
                  title: 'Delivery depends on your device and connection',
                  detail:
                      'Nearby Help needs internet and location access. Calls and texts depend on your carrier and require a working phone.',
                ),
                const _SafetyCard(
                  icon: Icons.lock_outline,
                  title: 'You control location sharing',
                  detail:
                      'You can include one current location in a private request for your chosen Circle contact.',
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  value: _acknowledged,
                  onChanged: _saving
                      ? null
                      : (value) =>
                          setState(() => _acknowledged = value ?? false),
                  title: const Text('I understand how Guardian works'),
                ),
                const Align(
                  alignment: Alignment.centerLeft,
                  child: PrivacyPolicyLink(),
                ),
              ],
            ],
          ),
        ),
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
          child: Center(
            heightFactor: 1,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  FilledButton(
                    onPressed: _lastStep
                        ? (_acknowledged && !_saving
                            ? _completeOnboarding
                            : null)
                        : () => setState(() => _step++),
                    child: Text(
                      _saving
                          ? 'Saving…'
                          : _lastStep
                              ? 'Continue to sign in'
                              : 'Continue',
                    ),
                  ),
                  TextButton.icon(
                    onPressed: () => context.push(Routes.emergency),
                    icon: Icon(Icons.emergency_outlined, color: colors.error),
                    label: const Text('Open emergency tools'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SafetyCard extends StatelessWidget {
  const _SafetyCard({
    required this.icon,
    required this.title,
    required this.detail,
  });

  final IconData icon;
  final String title;
  final String detail;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CircleAvatar(
              backgroundColor: colors.primaryContainer,
              foregroundColor: colors.onPrimaryContainer,
              child: Icon(icon, size: 20),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: theme.textTheme.titleMedium),
                  const SizedBox(height: 4),
                  Text(detail,
                      style: TextStyle(color: colors.onSurfaceVariant)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
