import 'package:flutter/material.dart';
import 'package:guardian/core/services/sos_recovery_journal.dart';

typedef HomeRecoveryLoader = Future<List<SosRecoveryEntry>> Function(String owner);

/// Displays a device-local reminder, not a server delivery or safety claim.
/// Construct only when the current emergency controls are idle and a verified
/// owner is present. The journal stays the sole state source.
class HomeRecoveryReview extends StatefulWidget {
  const HomeRecoveryReview({
    super.key,
    required this.owner,
    required this.openReview,
    this.loadEntries,
  });

  final String owner;
  final Future<void> Function() openReview;
  final HomeRecoveryLoader? loadEntries;

  @override
  State<HomeRecoveryReview> createState() => _HomeRecoveryReviewState();
}

class _HomeRecoveryReviewState extends State<HomeRecoveryReview> {
  late Future<List<SosRecoveryEntry>> _entries;
  late final AppLifecycleListener _lifecycle;
  bool _reviewing = false;

  Future<List<SosRecoveryEntry>> _load() async =>
      (widget.loadEntries ?? SosRecoveryJournal.restore)(widget.owner)
          .timeout(const Duration(seconds: 2));

  void _refresh() {
    if (!mounted) return;
    setState(() => _entries = _load());
  }

  @override
  void initState() {
    super.initState();
    _entries = _load();
    _lifecycle = AppLifecycleListener(onResume: _refresh);
  }

  @override
  void didUpdateWidget(covariant HomeRecoveryReview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.owner != widget.owner) {
      _entries = _load();
    }
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _review() async {
    if (_reviewing) return;
    setState(() => _reviewing = true);
    try {
      await widget.openReview();
    } finally {
      if (mounted) {
        setState(() {
          _reviewing = false;
          _entries = _load();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return FutureBuilder<List<SosRecoveryEntry>>(
      // Never reuse a prior account's asynchronous snapshot on account change.
      key: ValueKey(widget.owner),
      future: _entries,
      builder: (context, snapshot) {
        // Do not hide or defer any emergency control while checking storage.
        if (snapshot.connectionState != ConnectionState.done) {
          return const SizedBox.shrink();
        }
        final entries = snapshot.data ?? const <SosRecoveryEntry>[];
        if (!snapshot.hasError && entries.isEmpty) {
          return const SizedBox.shrink();
        }
        final unresolvedClosure = entries.any((entry) => entry.closeRequested);
        final title = snapshot.hasError
            ? 'Previous SOS status unavailable'
            : 'Previous SOS may be unconfirmed';
        final detail = snapshot.hasError
            ? 'This device could not check earlier Circle SOS reminders. Review Circle before assuming a request is closed.'
            : unresolvedClosure
                ? 'A closure request may still need confirmation. Review Circle for the latest status.'
                : 'An earlier Circle SOS may still be open. A local reminder does not confirm delivery.';
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Card(
            margin: EdgeInsets.zero,
            color: colors.surfaceContainerHigh,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Semantics(
                    header: true,
                    liveRegion: true,
                    child: Text(title,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(detail, style: theme.textTheme.bodyMedium),
                  const SizedBox(height: 8),
                  OutlinedButton(
                    key: const Key('home-review-previous-sos'),
                    onPressed: _reviewing ? null : _review,
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(48, 48),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 8,
                      ),
                    ),
                    child: const Text('Review Circle',
                      textAlign: TextAlign.center,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
