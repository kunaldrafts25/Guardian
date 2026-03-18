import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

class PrivacyPolicyLink extends StatelessWidget {
  const PrivacyPolicyLink({
    super.key,
    this.url = const String.fromEnvironment('GUARDIAN_PRIVACY_POLICY_URL'),
  });

  final String url;

  @override
  Widget build(BuildContext context) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.authority.contains('@')) {
      return const SizedBox.shrink();
    }

    return TextButton.icon(
      icon: const Icon(Icons.open_in_new, size: 18),
      label: const Text('Privacy policy'),
      onPressed: () async {
        try {
          if (await launchUrl(uri, mode: LaunchMode.externalApplication))
            return;
        } catch (_) {
          // The system browser may be missing or disabled.
        }
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Could not open the privacy policy.')),
          );
        }
      },
    );
  }
}
