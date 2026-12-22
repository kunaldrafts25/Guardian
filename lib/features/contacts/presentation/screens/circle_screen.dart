import 'dart:async';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:go_router/go_router.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:guardian/app/routes.dart';
import 'package:guardian/core/providers/auth_provider.dart';
import 'package:guardian/core/providers/safe_route_provider.dart';
import 'package:guardian/core/services/circle_service.dart';
import 'package:guardian/core/services/sos_recovery_journal.dart';
import 'package:guardian/core/services/sos_service.dart';
import 'package:guardian/core/services/guardian_backend.dart';
import 'package:guardian/core/services/nearby_help_service.dart';
import 'package:guardian/core/services/trip_detour.dart';
import 'package:guardian/core/widgets/emergency_number_picker.dart';
import 'package:guardian/core/providers/sos_settings_provider.dart';
import 'package:uuid/uuid.dart';
import 'package:url_launcher/url_launcher.dart';

class CircleScreen extends ConsumerWidget {
  const CircleScreen({super.key, this.initialKind = 'stay', this.sosId});

  final String initialKind;
  final String? sosId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final owner = ref.watch(currentUserProvider.select((user) => user?.uid));
    return Scaffold(
      appBar: AppBar(title: const Text('Guardian Circle')),
      body: owner == null
          ? const Center(child: Text('Sign in to use Guardian Circle.'))
          : _CircleAccount(
              key: ValueKey((owner, initialKind, sosId)),
              owner: owner,
              initialKind: initialKind,
              sosId: sosId,
            ),
    );
  }
}

class _CircleAccount extends ConsumerStatefulWidget {
  const _CircleAccount({
    super.key,
    required this.owner,
    required this.initialKind,
    this.sosId,
  });

  final String owner;
  final String initialKind;
  final String? sosId;

  @override
  ConsumerState<_CircleAccount> createState() => _CircleAccountState();
}

class _CircleAccountState extends ConsumerState<_CircleAccount> {
  static const _uuid = Uuid();
  static const _options = {
    'stay': 'Stay with me',
    'trip': 'Safety Trip',
    'practice': 'Practice alert',
    'sos': 'Send Circle SOS',
  };
  static const _preferences = {
    'any': 'Any reply',
    'text': 'Text only',
    'noCall': 'Don’t call me',
    'noReply': 'I can’t safely reply',
  };

  Map<String, dynamic> _data = const {};
  late String _kind = widget.initialKind;
  String _quiet = 'any';
  String? _primary;
  String? _backup;
  String? _id;
  String? _guest;
  String? _notice;
  String? _sosContact;
  List<SosRecoveryEntry> _recoveries = const [];
  bool _recoveryUnavailable = false;
  bool _busy = false;
  bool _loaded = false;
  int _minutes = 15;
  bool _shareFix = false;
  Position? _preparedFix;
  Timer? _refreshTimer;
  late final AppLifecycleListener _lifecycle;
  StreamSubscription<Position>? _positions;
  String? _monitoringId;
  DateTime? _lastFix;
  bool _detour = false;
  Timer? _clock;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onHide: _stopMonitoring,
      onResume: () { if (mounted) unawaited(_run()); },
    );
    _refreshTimer = Timer.periodic(const Duration(seconds: 20), (_) {
      if (mounted &&
          ModalRoute.of(context)?.isCurrent == true &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
          (_recoveries.any((entry) => entry.closeRequested) ||
              _items('received').isNotEmpty ||
              _items('sent').any((item) =>
                  const ['open', 'scheduled'].contains(item['state'])))) {
        unawaited(_run());
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _run();
    });
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _clock?.cancel();
    _refreshTimer?.cancel();
    unawaited(_positions?.cancel());
    super.dispose();
  }

  void _stopMonitoring() {
    unawaited(_positions?.cancel());
    _positions = null;
    _clock?.cancel();
    if (mounted) {
      setState(() {
        _monitoringId = null;
        _lastFix = null;
        _detour = false;
      });
    }
  }

  Future<void> _monitor(Map<String, dynamic> item) => _run(() async {
        final preview =
            ref.read(safeRouteProvider).currentRoute?.polylinePoints;
        final route = preview != null && preview.length >= 2
            ? preview
            : await _pasteRoute();
        if (route == null || !mounted) return;
        try {
          await NearbyHelpService.currentPosition(requestPermission: true)
              .timeout(const Duration(seconds: 12));
        } catch (_) {
          if (mounted) {
            setState(() =>
                _notice = 'Location unavailable. Your timer is still synced.');
          }
          return;
        }
        if (!mounted ||
            WidgetsBinding.instance.lifecycleState !=
                AppLifecycleState.resumed) {
          return;
        }
        _stopMonitoring();
        final id = item['id'] as String;
        final due = DateTime.fromMillisecondsSinceEpoch(item['dueAt'] as int);
        final detector = TripDetour(route);
        setState(() => _monitoringId = id);
        _clock = Timer.periodic(const Duration(seconds: 5), (_) {
          if (!DateTime.now().isBefore(due)) {
            _stopMonitoring();
            unawaited(_run());
          } else if (mounted) {
            setState(() {});
          }
        });
        _positions = Geolocator.getPositionStream(
          locationSettings:
              const LocationSettings(accuracy: LocationAccuracy.high),
        ).listen((position) {
          if (!mounted || _monitoringId != id) return;
          final now = DateTime.now();
          final detour = detector.observe(position, now);
          setState(() {
            _lastFix = position.accuracy > 0 && position.accuracy <= 35
                ? position.timestamp
                : _lastFix;
            _detour = _detour || detour;
          });
        }, onError: (Object _) => _stopMonitoring());
      });

  Future<List<LatLng>?> _pasteRoute() {
    String input = '';
    bool invalid = false;
    return showDialog<List<LatLng>>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          scrollable: true,
          title: const Text('Load a planned route'),
          content: TextField(
            minLines: 3,
            maxLines: 5,
            decoration: InputDecoration(
              labelText: 'Paste route data',
              helperText: 'Use a GeoJSON LineString. It stays on this phone.',
              helperMaxLines: 3,
              errorText: invalid ? 'This route could not be read.' : null,
            ),
            onChanged: (value) {
              input = value;
              if (invalid) update(() => invalid = false);
            },
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Use timer only'),
            ),
            FilledButton(
              onPressed: () {
                final route = TripDetour.parseRoute(input);
                if (route == null) {
                  update(() => invalid = true);
                } else {
                  Navigator.pop(context, route);
                }
              },
              child: const Text('Load route'),
            ),
          ],
        ),
      ),
    );
  }

  List<Map<String, dynamic>> _items(String key) =>
      (_data[key] as List? ?? []).cast<Map>().map((item) {
        return Map<String, dynamic>.from(item);
      }).toList();

  Future<Map<String, dynamic>> _call(
    String action, [
    Map<String, dynamic> data = const {},
  ]) =>
      CircleService.call(widget.owner, action, data);

  Future<void> _run([Future<void> Function()? change]) async {
    if (_busy) return;
    const retryMessage =
        'Guardian could not confirm the update. Refresh or retry.';
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      await change?.call();
      if (!mounted) return;
      try {
        final recovered = await SosRecoveryJournal.restore(widget.owner);
        if (mounted) {
          setState(() {
            _recoveries = recovered;
            _recoveryUnavailable = false;
          });
        }
      } catch (_) {
        if (mounted) setState(() => _recoveryUnavailable = true);
      }
      final sosContact = await CircleService.sosContact(widget.owner);
      unawaited(CircleService.retrySosClosures(widget.owner));
      final data = await _call('list');
      // An authoritative sent-list receipt can confirm a closure whose direct
      // response was lost. An absent or expired record does not confirm safety.
      try {
        for (final row in (data['sent'] as List? ?? const [])) {
          if (row is Map && row['id'] is String &&
              row['kind'] == 'sos' &&
              const ['safe', 'cancelled'].contains(row['state'])) {
            await SosRecoveryJournal.confirmClosure(widget.owner,
                row['id'] as String, Map<String, dynamic>.from(row));
          }
        }
        final recovered = await SosRecoveryJournal.restore(widget.owner);
        if (mounted) setState(() => _recoveries = recovered);
      } catch (_) {
        if (mounted) setState(() => _recoveryUnavailable = true);
      }
      if (mounted) {
        setState(() {
          _data = data;
          _loaded = true;
          _sosContact = sosContact;
        });
      }
    } on FirebaseFunctionsException catch (error) {
      if (mounted) {
        setState(() {
          _data = {..._data, 'received': []};
          _notice = switch (error.code) {
            'failed-precondition' ||
            'resource-exhausted' =>
              error.message ?? retryMessage,
            'invalid-argument' => 'Check the details and try again.',
            _ => retryMessage,
          };
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _data = {..._data, 'received': []};
          _notice = retryMessage;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _closeRecoveredSos(SosRecoveryEntry entry) async {
    if (SosService.instance.hasActiveAlert) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Close a previous SOS?'),
        content: const Text(
          'Only continue if you are safe. Guardian may still need to confirm '
          'closure with the server. This does not send a new SOS.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false),
              child: const Text('Not now')),
          TextButton(onPressed: () => Navigator.pop(context, true),
              child: const Text('I am safe — request closure')),
        ],
      ),
    );
    if (!mounted || confirmed != true || SosService.instance.hasActiveAlert) {
      return;
    }
    await _run(() => CircleService.closeSos(widget.owner, entry.id,
        startedAt: entry.recordedAt, action: 'safe'));
  }

  Future<void> _chooseSosContact(Map<String, dynamic> contact) async {
    final pair = contact['id'] as String;
    final removing = _sosContact == pair;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
            removing ? 'Turn off automatic Circle SOS?' : 'Choose SOS contact'),
        content: Text(removing
            ? 'You can still send Circle alerts manually.'
            : 'When SOS starts, Guardian will alert ${contact['name']} and share one recent, accurate location when available. This setting applies to this device.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(removing ? 'Turn off' : 'Use for SOS'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _run(() async {
      await CircleService.setSosContact(widget.owner, removing ? null : pair);
      if (mounted) setState(() => _sosContact = removing ? null : pair);
    });
  }

  Future<void> _invite() async {
    String name = '';
    String email = '';
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('Invite a trusted contact'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
                'Ask them to sign in with this verified email and accept your invitation in Guardian Circle.'),
            TextField(
              decoration: const InputDecoration(labelText: 'Contact name'),
              maxLength: 80,
              onChanged: (value) => name = value,
            ),
            TextField(
              decoration: const InputDecoration(labelText: 'Email address'),
              maxLength: 254,
              keyboardType: TextInputType.emailAddress,
              onChanged: (value) => email = value,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Invite'),
          ),
        ],
      ),
    );
    if (accepted != true || !mounted) return;
    await _run(() async {
      await _call('invite', {'id': _uuid.v4(), 'email': email, 'label': name});
    });
  }

  Future<void> _send({bool guest = false}) => _run(() async {
        if (!guest && _shareFix && _id == null) {
          _preparedFix = await NearbyHelpService.currentPosition()
              .timeout(const Duration(seconds: 12));
          if (!mounted) return;
        }
        final fix = guest || !_shareFix ? null : _preparedFix;
        final id =
            _id ??= _kind == 'sos' ? widget.sosId ?? _uuid.v4() : _uuid.v4();
        final guestCode = guest ? _guest ??= _uuid.v4() : null;
        await _call('create', {
          'id': id,
          'kind': _kind,
          'quiet': _quiet,
          'minutes': _minutes,
          if (guest) 'guest': guestCode,
          if (!guest) 'primary': _primary,
          if (!guest && _kind == 'stay') 'backup': _backup,
          if (fix != null)
            'privateFix': {
              'latitude': fix.latitude,
              'longitude': fix.longitude,
              'accuracy': fix.accuracy,
              'time': fix.timestamp.millisecondsSinceEpoch,
            },
        });
        if (!mounted) return;
        _id = null;
        _guest = null;
        _preparedFix = null;
        _shareFix = false;
        if (guest && guestCode != null) {
          final link = GuardianBackend.httpsOrigin!
              .resolve('/circle')
              .replace(fragment: '$id.$guestCode')
              .toString();
          await _showLink(link);
        }
        if (mounted) setState(() => _notice = 'Server received your request.');
      });

  Future<void> _showLink(String link) => showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Share with one trusted person'),
          content: SelectableText(
              'Anyone who has this link can reply until it expires. The link contains no location.\n\n$link'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Done'),
            ),
            FilledButton(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: link));
                if (context.mounted) Navigator.pop(context);
              },
              child: const Text('Copy link'),
            ),
          ],
        ),
      );

  String _status(Map<String, dynamic> item, {required bool sent}) {
    switch (item['state']) {
      case 'safe':
        return 'Requester marked themselves safe';
      case 'cancelled':
        return 'Cancelled by requester';
      case 'expired':
        return 'Expired · safety unconfirmed';
      case 'scheduled':
        return 'Timer synced · check-in due ${_time(item['dueAt'])}';
    }
    final reply = switch (item['reply']) {
      'acknowledged' => 'Contact acknowledged',
      'unavailable' => 'Contact is unavailable',
      'contactedHelp' => 'Contact says they reached out for help',
      _ => 'No reply yet',
    };
    final prefix =
        sent && item['sentToBackup'] == true ? 'Sent to backup inbox · ' : '';
    return '$prefix$reply · open until ${_time(item['expiresAt'])}';
  }

  String _time(Object? value) => TimeOfDay.fromDateTime(
        DateTime.fromMillisecondsSinceEpoch(value as int),
      ).format(context);

  @override
  Widget build(BuildContext context) {
    final contacts = _items('contacts');
    final enrolled =
        contacts.where((item) => item['accepted'] == true).toList();
    final primary =
        enrolled.any((item) => item['id'] == _primary) ? _primary : null;
    final backupOptions = enrolled.where((item) => item['id'] != primary);
    final selectionsLocked = _id != null;
    final existingSos = widget.sosId != null &&
        _items('sent').any((item) => item['id'] == widget.sosId);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (_busy) const LinearProgressIndicator(),
        if (_notice != null) Semantics(liveRegion: true, child: Text(_notice!)),
        if (_recoveryUnavailable)
          const Text('Previous SOS recovery could not be checked on this device. '
              'Review your sent requests before assuming they are closed.'),
        if (_recoveries.isNotEmpty && !SosService.instance.hasActiveAlert)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Previous SOS may be unconfirmed',
                      style: TextStyle(fontWeight: FontWeight.bold)),
                  const Text('A previous request may still be open. A local '
                      'reminder is not proof that anyone received your alert.'),
                  for (final entry in _recoveries) ...[
                    Text(entry.closeRequested
                        ? 'Closure requested · not yet confirmed'
                        : 'SOS started at ${_time(entry.recordedAt)} · check status'),
                    if (!entry.closeRequested)
                      TextButton(
                        onPressed: _busy ? null : () => _closeRecoveredSos(entry),
                        child: const Text('I am safe — request closure'),
                      ),
                  ],
                ],
              ),
            ),
          ),
        Wrap(
          spacing: 8,
          children: [
            TextButton(
              onPressed: () => context.push(Routes.contacts),
              child: const Text('Emergency contacts'),
            ),
            TextButton(
                onPressed: _busy ? null : _run, child: const Text('Refresh')),
            TextButton(
                onPressed: _busy ? null : _invite,
                child: const Text('Invite contact')),
            TextButton(
              onPressed: _busy
                  ? null
                  : () => _run(() async {
                        final enabled = await CircleService.enableNotifications(
                            widget.owner);
                        if (mounted) {
                          setState(() => _notice = enabled
                              ? 'Private Circle notifications enabled.'
                              : 'Allow notifications in device settings to receive Circle updates.');
                        }
                      }),
              child: const Text('Enable notifications'),
            ),
          ],
        ),
        for (final invite in _items('invitations'))
          ListTile(
            title: Text(invite['name'] as String),
            subtitle: Text(invite['accepted'] == true
                ? 'Allowed to send you Circle requests'
                : 'Wants to send you Circle requests'),
            trailing: PopupMenuButton<String>(
              onSelected: (action) => _run(() async {
                await _call(action, {'id': invite['id']});
              }),
              itemBuilder: (_) => [
                if (invite['accepted'] != true)
                  const PopupMenuItem(
                      value: 'allow', child: Text('Allow requests')),
                const PopupMenuItem(
                    value: 'revoke', child: Text('Decline or remove')),
              ],
            ),
          ),
        for (final contact in contacts)
          ListTile(
            title: Text(contact['name'] as String),
            subtitle: Text(contact['accepted'] == true
                ? contact['id'] == _sosContact
                    ? 'Automatic SOS contact'
                    : 'Accepted'
                : 'Waiting for consent'),
            onTap: !_busy &&
                    GuardianBackend.directDownload &&
                    contact['accepted'] == true
                ? () => _chooseSosContact(contact)
                : null,
            trailing: IconButton(
              tooltip: 'Remove contact',
              onPressed: _busy
                  ? null
                  : () => _run(() async {
                        await _call('revoke', {'id': contact['id']});
                        if (contact['id'] == _sosContact) {
                          await CircleService.setSosContact(widget.owner, null);
                        }
                      }),
              icon: const Icon(Icons.person_remove_outlined),
            ),
          ),
        if (GuardianBackend.directDownload &&
            contacts.any((contact) => contact['accepted'] == true))
          const Text(
              'Tap an accepted contact to choose who gets automatic SOS alerts.'),
        const SizedBox(height: 16),
        DropdownButtonFormField<String>(
          value: _kind,
          decoration: const InputDecoration(labelText: 'Request'),
          items: _options.entries
              .where((entry) => entry.key != 'sos' || widget.sosId != null)
              .map((entry) =>
                  DropdownMenuItem(value: entry.key, child: Text(entry.value)))
              .toList(),
          onChanged: _busy || selectionsLocked || widget.sosId != null
              ? null
              : (value) => setState(() {
                    _kind = value!;
                    _shareFix = false;
                  }),
        ),
        if (_kind == 'practice')
          const Text('Practice only. This reaches your chosen Circle contact.'),
        if (_kind == 'trip')
          const Text(
              'The synced timer can alert your chosen contact if you miss your check-in. Optional route checks run while this screen is open.'),
        DropdownButtonFormField<String>(
          value: _quiet,
          decoration: const InputDecoration(labelText: 'Contact preference'),
          items: _preferences.entries
              .map((entry) =>
                  DropdownMenuItem(value: entry.key, child: Text(entry.value)))
              .toList(),
          onChanged: _busy || selectionsLocked
              ? null
              : (value) => setState(() => _quiet = value!),
        ),
        DropdownButtonFormField<String>(
          value: primary,
          decoration: const InputDecoration(labelText: 'Circle contact'),
          items: enrolled.map(_contactItem).toList(),
          onChanged: _busy || selectionsLocked
              ? null
              : (value) => setState(() {
                    _primary = value;
                    _backup = null;
                    _shareFix = false;
                  }),
        ),
        if (primary != null && const ['sos', 'stay'].contains(_kind))
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Include my current location once'),
            subtitle:
                const Text('Only the selected Circle contact receives it.'),
            value: _shareFix,
            onChanged: _busy || selectionsLocked
                ? null
                : (value) => setState(() => _shareFix = value == true),
          ),
        if (_kind == 'stay' && primary != null && backupOptions.isNotEmpty)
          DropdownButtonFormField<String>(
            value: backupOptions.any((item) => item['id'] == _backup)
                ? _backup
                : '',
            decoration:
                const InputDecoration(labelText: 'Backup after two minutes'),
            items: [
              const DropdownMenuItem(value: '', child: Text('No backup')),
              ...backupOptions.map(_contactItem),
            ],
            onChanged: _busy || selectionsLocked
                ? null
                : (value) =>
                    setState(() => _backup = value == '' ? null : value),
          ),
        if (_kind == 'stay' || _kind == 'trip')
          DropdownButtonFormField<int>(
            value: _minutes,
            decoration: InputDecoration(
                labelText: _kind == 'trip' ? 'Check in by' : 'Expires in'),
            items: [
              for (final minutes in [5, 10, 15, 30, 60, 90, 120, 180])
                DropdownMenuItem(
                    value: minutes, child: Text('$minutes minutes')),
            ],
            onChanged: _busy || selectionsLocked
                ? null
                : (value) => setState(() => _minutes = value!),
          ),
        const SizedBox(height: 12),
        FilledButton(
          onPressed: _busy ||
                  !_loaded ||
                  primary == null ||
                  _guest != null ||
                  existingSos
              ? null
              : () => _send(),
          child: Text(_kind == 'trip' ? 'Start Safety Trip' : 'Send request'),
        ),
        if (existingSos)
          const Text(
              'This SOS already has a Circle request. Use its status below to close it.'),
        if (_kind == 'stay' && GuardianBackend.httpsOrigin != null)
          OutlinedButton(
            onPressed: _busy || !_loaded || (_id != null && _guest == null)
                ? null
                : () => _send(guest: true),
            child: const Text('Create link for a contact without Guardian'),
          ),
        for (final request in _items('received'))
          _requestCard(request, sent: false),
        for (final request in _items('sent')) _requestCard(request, sent: true),
      ],
    );
  }

  DropdownMenuItem<String> _contactItem(Map<String, dynamic> item) =>
      DropdownMenuItem(
        value: item['id'] as String,
        child: Text(item['name'] as String, overflow: TextOverflow.ellipsis),
      );

  Widget _requestCard(Map<String, dynamic> item, {required bool sent}) {
    final kind = _options[item['kind']];
    final state = item['state'];
    final monitoring = _monitoringId == item['id'];
    final fix = _lastFix;
    final sharedFix = item['privateFix'];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(sent ? 'Sent · $kind' : '$kind · ${item['senderName']}'),
            Text(_preferences[item['quiet']] ?? ''),
            Text(_status(item, sent: sent)),
            if (!sent &&
                state == 'open' &&
                sharedFix is Map &&
                (item['expiresAt'] as int) >
                    DateTime.now().millisecondsSinceEpoch) ...[
              Text('Location recorded at ${_time(sharedFix['time'])}'),
              TextButton(
                onPressed:
                    _busy ? null : () => _openSharedFix(item['id'] as String),
                child: const Text('View location in Google Maps'),
              ),
            ],
            if (sent && item['kind'] == 'trip' && state == 'scheduled') ...[
              if (monitoring) ...[
                Text(fix == null
                    ? 'Waiting for an accurate location fix'
                    : 'Last accurate fix ${TimeOfDay.fromDateTime(fix).format(context)}'
                        '${DateTime.now().difference(fix) > const Duration(seconds: 25) ? ' · stale' : ''}'),
                if (_detour)
                  Semantics(
                    liveRegion: true,
                    child: const Text(
                        'You may be off route. Check in, extend the trip, or ask for help.'),
                  ),
                TextButton(
                    onPressed: _stopMonitoring,
                    child: const Text('Use timer only')),
              ] else
                TextButton(
                  onPressed: _busy ? null : () => _monitor(item),
                  child: const Text('Check my planned route'),
                ),
              if (monitoring && _detour)
                EmergencyDialerButton(
                    savedNumber:
                        ref.watch(sosSettingsProvider).emergencyNumber),
            ],
            if (sent && (state == 'open' || state == 'scheduled'))
              Wrap(
                children: [
                  _action(item, 'safe', 'I’m safe'),
                  _action(item, 'cancel', 'Cancel'),
                  if (state == 'scheduled') ...[
                    _action(item, 'extend', 'Extend 10 minutes'),
                    _action(item, 'sendNow', 'Send help request now'),
                  ],
                ],
              ),
            if (!sent && state == 'open')
              Wrap(
                children: [
                  _action(item, 'reply', 'I’m here', reply: 'acknowledged'),
                  _action(item, 'reply', 'Unavailable', reply: 'unavailable'),
                  _action(item, 'reply', 'I contacted help',
                      reply: 'contactedHelp'),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _action(Map<String, dynamic> item, String action, String label,
          {String? reply}) =>
      TextButton(
        onPressed: _busy
            ? null
            : () => _run(() async {
                  await _call(action, {
                    'id': item['id'],
                    if (reply != null) 'reply': reply,
                  });
                  if (mounted &&
                      _monitoringId == item['id'] &&
                      action != 'reply') {
                    _stopMonitoring();
                  }
                }),
        child: Text(label),
      );

  Future<void> _openSharedFix(String id) => _run(() async {
        final latest = await _call('list');
        if (!mounted) return;
        final received = (latest['received'] as List? ?? []).whereType<Map>();
        final fix = received
            .where((item) => item['id'] == id)
            .firstOrNull?['privateFix'];
        if (fix is Map) {
          final uri = Uri.https('www.google.com', '/maps/search/', {
            'api': '1',
            'query': '${fix['latitude']},${fix['longitude']}',
          });
          if (await launchUrl(uri, mode: LaunchMode.externalApplication)) {
            return;
          }
        }
        if (mounted) setState(() => _notice = 'Location is unavailable.');
      });
}
