import 'dart:async';
import 'dart:convert';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:guardian/app/routes.dart';
import 'package:guardian/core/providers/auth_provider.dart';
import 'package:guardian/core/providers/sos_settings_provider.dart';
import 'package:guardian/core/services/guardian_backend.dart';
import 'package:guardian/core/widgets/emergency_number_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:uuid/uuid.dart';

class StaffedPlacesScreen extends ConsumerWidget {
  const StaffedPlacesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final uid = ref.watch(currentUserProvider.select((user) => user?.uid));
    return Scaffold(
      appBar: AppBar(title: const Text('Staffed places')),
      body: uid == null
          ? const Center(child: Text('Sign in to view staffed places.'))
          : _Directory(key: ValueKey(uid), uid: uid),
    );
  }
}

class _Directory extends ConsumerStatefulWidget {
  const _Directory({super.key, required this.uid});

  final String uid;

  @override
  ConsumerState<_Directory> createState() => _DirectoryState();
}

class _DirectoryState extends ConsumerState<_Directory> {
  static const _cacheKey = 'public_staffed_places';
  Map<String, dynamic> _response = const {};
  List<Map<String, dynamic>> _cached = const [];
  bool _busy = false;
  bool _fresh = false;
  String? _notice;
  String? _requestId;
  String? _requestVenue;
  bool _stepFree = false;
  bool _cannotMove = false;
  Timer? _updates;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await _loadCache();
      if (mounted) await _update();
    });
    _updates = Timer.periodic(const Duration(seconds: 15), (_) {
      if (mounted &&
          ModalRoute.of(context)?.isCurrent == true &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
          (_response['role'] != null ||
              _items(_response['requests']).any((request) =>
                  const ['waiting', 'confirmed'].contains(request['state'])))) {
        unawaited(_update());
      }
    });
  }

  @override
  void dispose() {
    _updates?.cancel();
    super.dispose();
  }

  bool get _sameAccount =>
      mounted && ref.read(currentUserProvider)?.uid == widget.uid;

  List<Map<String, dynamic>> _items(Object? value) => (value as List? ?? [])
      .cast<Map>()
      .map((item) => Map<String, dynamic>.from(item))
      .toList();

  Future<void> _loadCache() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = _items(jsonDecode(prefs.getString(_cacheKey) ?? '[]'));
      final cutoff = DateTime.now()
          .subtract(const Duration(days: 30))
          .millisecondsSinceEpoch;
      if (mounted) {
        setState(() => _cached = saved
            .where((place) => (place['verifiedAt'] as int) > cutoff)
            .toList());
      }
    } catch (_) {
      // The directory can still be loaded from the server.
    }
  }

  Future<Map<String, dynamic>> _call(
      String action, Map<String, Object?> data) async {
    if (!_sameAccount) throw StateError('Account changed');
    return (await GuardianBackend.callable(
      'staffedPlaces',
      HttpsCallableOptions(timeout: const Duration(seconds: 10)),
    ).call<Map<String, dynamic>>({
      ...data,
      'action': action,
      'expectedOwner': widget.uid,
    }))
        .data;
  }

  Future<void> _update(
      [String? action, Map<String, Object?> data = const {}]) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _notice = null;
    });
    var changed = false;
    try {
      if (action != null) {
        await _call(action, data);
        changed = true;
        if (_sameAccount && action == 'request') {
          _requestId = null;
          _requestVenue = null;
        }
      }
      final response = await _call('directory', const {});
      if (!_sameAccount) return;
      final places = _items(response['places']);
      setState(() {
        _response = response;
        _cached = places;
        _fresh = true;
        if (changed)
          _notice = action == 'request'
              ? 'Server received your request.'
              : 'Update saved.';
      });
      try {
        await (await SharedPreferences.getInstance())
            .setString(_cacheKey, jsonEncode(places));
      } catch (_) {
        // Offline caching is optional.
      }
    } on FirebaseFunctionsException catch (error) {
      if (_sameAccount)
        setState(() {
          _fresh = false;
          _notice = changed
              ? 'Update saved. Refresh to see the latest status.'
              : error.message ?? 'Guardian could not confirm the update.';
        });
    } catch (_) {
      if (_sameAccount)
        setState(() {
          _fresh = false;
          _notice = 'Guardian could not load the staffed directory.';
        });
    } finally {
      if (_sameAccount) setState(() => _busy = false);
    }
  }

  Future<void> _directions(Map<String, dynamic> place) async {
    try {
      if (await launchUrl(
        Uri.https('www.google.com', '/maps/dir/', {
          'api': '1',
          'destination': '${place['latitude']},${place['longitude']}',
          'travelmode': 'walking',
        }),
        mode: LaunchMode.externalApplication,
      )) return;
    } catch (_) {
      // The entrance is also shown as text.
    }
    if (mounted) setState(() => _notice = 'Could not open directions.');
  }

  @override
  Widget build(BuildContext context) {
    final number =
        ref.watch(sosSettingsProvider.select((value) => value.emergencyNumber));
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Wrap(
          spacing: 8,
          children: [
            EmergencyDialerButton(savedNumber: number),
            TextButton(
                onPressed: () => context.push(Routes.circle),
                child: const Text('Ask Circle')),
            TextButton(
                onPressed: _busy ? null : _update,
                child: const Text('Refresh')),
          ],
        ),
        if (_busy) const LinearProgressIndicator(),
        if (_notice != null) Semantics(liveRegion: true, child: Text(_notice!)),
        if (!_fresh && _cached.isNotEmpty)
          const Text(
              'Saved directory. Staffing and requests require a fresh connection.'),
        if (!_busy && _cached.isEmpty)
          const Text(
              'No verified places are available here. You can ask Circle or open the emergency dialer.'),
        for (final item in _items(_response['requests'])) _requestCard(item),
        if (_fresh && _response['role'] != null)
          for (final item in _items(_response['staffQueue']))
            _requestCard(item, staff: true),
        for (final place in _cached)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(place['name'] as String,
                      style: Theme.of(context).textTheme.titleMedium),
                  Text(place['entrance'] as String),
                  Text(place['hours'] as String),
                  Text(place['stepFree'] == true
                      ? 'Step-free entrance'
                      : 'Step-free access unconfirmed'),
                  Text(
                      'Verified ${MaterialLocalizations.of(context).formatMediumDate(
                    DateTime.fromMillisecondsSinceEpoch(
                        place['verifiedAt'] as int),
                  )}'),
                  Wrap(
                    children: [
                      TextButton(
                          onPressed: () => _directions(place),
                          child: const Text('Directions to the entrance')),
                      TextButton(
                        onPressed:
                            _busy || !_fresh ? null : () => _select(place),
                        child: const Text('Ask this desk'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Future<void> _select(Map<String, dynamic> place) async {
    final venue = place['id'] as String;
    if (_requestVenue != venue || _requestId == null) {
      var stepFree = false;
      var cannotMove = false;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => StatefulBuilder(
          builder: (context, update) => AlertDialog(
            scrollable: true,
            title: const Text('Ask the staffed desk'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                    'Wait for the desk to confirm. The desk receives only the options you choose below.'),
                CheckboxListTile(
                  title: const Text('I need step-free access'),
                  value: stepFree,
                  onChanged: (value) => update(() => stepFree = value == true),
                ),
                CheckboxListTile(
                  title: const Text('I cannot safely move'),
                  value: cannotMove,
                  onChanged: (value) =>
                      update(() => cannotMove = value == true),
                ),
              ],
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Cancel')),
              FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('Send')),
            ],
          ),
        ),
      );
      if (confirmed != true || !_sameAccount) return;
      _requestVenue = venue;
      _requestId = const Uuid().v4();
      _stepFree = stepFree;
      _cannotMove = cannotMove;
    }
    await _update('request', {
      'id': _requestId,
      'venue': venue,
      'stepFree': _stepFree,
      'cannotMove': _cannotMove
    });
  }

  Widget _requestCard(Map<String, dynamic> item, {bool staff = false}) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final state = switch ((_fresh, item['state'])) {
      (false, _) => 'unknown',
      (true, 'confirmed') when (item['until'] as int) <= now => 'unavailable',
      (true, 'waiting') when (item['replyBy'] as int) <= now => 'noReply',
      (_, final status) => status,
    };
    String time(Object? value) => TimeOfDay.fromDateTime(
          DateTime.fromMillisecondsSinceEpoch(value as int),
        ).format(context);
    final description = switch (state) {
      'waiting' => 'Waiting for the desk until ${time(item['replyBy'])}',
      'confirmed' =>
        'Desk confirmed ${item['entrance']} until ${time(item['until'])}',
      'unavailable' =>
        'Confirmation expired or staffing changed. Use Circle or the emergency dialer.',
      'declined' => 'Desk declined. Use Circle or the emergency dialer.',
      'noReply' =>
        'The desk did not reply. Use Circle or the emergency dialer.',
      'safe' => 'Requester marked themselves safe',
      'cancelled' => 'Requester cancelled',
      'suspended' => 'Staff suspended the request. Safety remains unconfirmed.',
      _ => 'Status unconfirmed. Refresh before relying on the desk.',
    };
    Widget action(String code, String label) => TextButton(
          onPressed:
              _fresh && !_busy ? () => _update(code, {'id': item['id']}) : null,
          child: Text(label),
        );
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(staff
                ? 'Desk queue · ${item['name']}'
                : item['name'] as String),
            Text(description),
            if (item['stepFree'] == true)
              const Text('Step-free access requested'),
            if (item['cannotMove'] == true)
              const Text(
                  'Requester cannot safely move. Use the desk’s approved response procedure.'),
            if (state == 'waiting' || state == 'confirmed')
              Wrap(
                children: [
                  if (!staff) ...[
                    action('safe', 'I’m safe'),
                    action('cancel', 'Cancel request'),
                  ] else if (_response['role'] == 'moderator')
                    action('suspend', 'Suspend request')
                  else if (state == 'waiting') ...[
                    action('accept', 'Confirm entrance'),
                    action('decline', 'Decline'),
                  ],
                ],
              ),
          ],
        ),
      ),
    );
  }
}
