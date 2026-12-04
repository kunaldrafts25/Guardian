import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

Future<void> openOfflineHelpCard(BuildContext context) =>
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const _OfflineHelpCard()),
    );

class _OfflineHelpCard extends StatefulWidget {
  const _OfflineHelpCard();

  @override
  State<_OfflineHelpCard> createState() => _OfflineHelpCardState();
}

class _OfflineHelpCardState extends State<_OfflineHelpCard> {
  bool _hindi = false;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Show this screen')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            Wrap(
              spacing: 12,
              runSpacing: 8,
              children: [
                ChoiceChip(
                  label: const Text('English'),
                  selected: !_hindi,
                  onSelected: (_) => setState(() => _hindi = false),
                ),
                ChoiceChip(
                  label: const Text('हिन्दी'),
                  selected: _hindi,
                  onSelected: (_) => setState(() => _hindi = true),
                ),
              ],
            ),
            const SizedBox(height: 24),
            KeyedSubtree(
              key: ValueKey(_hindi),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _hindi ? 'कृपया मेरी मदद करें।' : 'Please help me.',
                    style: text.headlineMedium,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    _hindi
                        ? 'मुझे अभी बात करने में परेशानी हो रही है। क्या मैं यहाँ किसी कर्मचारी के पास इंतज़ार कर सकती हूँ? कृपया पूछें कि मुझे किस मदद की ज़रूरत है।'
                        : 'I’m having trouble speaking right now. May I wait here near a member of staff? Please ask me what help I need.',
                    style: text.headlineSmall,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 32),
            Text('Support in India', style: text.titleMedium),
            const Text(
              '112 for emergencies. The Women Helpline is available on 181 in 35 states and union territories, excluding West Bengal. One Stop Centres can help women affected by violence access medical, legal, and counselling support.',
            ),
            TextButton(
              onPressed: () async {
                try {
                  if (await launchUrl(Uri.https(
                      'missionshakti.wcd.gov.in', '/appointmentBooking'))) {
                    return;
                  }
                } catch (_) {
                  // Keep the offline information available.
                }
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                        content: Text(
                            'The official directory needs an internet connection.')),
                  );
                }
              },
              child: const Text('Open the official One Stop Centre directory'),
            ),
          ],
        ),
      ),
    );
  }
}
