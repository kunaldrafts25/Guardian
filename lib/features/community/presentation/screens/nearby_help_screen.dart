import 'dart:async';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:guardian/app/routes.dart';
import 'package:guardian/core/providers/auth_provider.dart';
import 'package:guardian/core/providers/sos_settings_provider.dart';
import 'package:guardian/core/services/sos_service.dart';
import 'package:guardian/core/services/guardian_backend.dart';
import 'package:guardian/core/services/nearby_help_service.dart';
import 'package:guardian/core/services/nearby_help_availability_cache.dart';
import 'package:guardian/core/services/nearby_help_pending_actions.dart';
import 'package:guardian/core/widgets/emergency_number_picker.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:uuid/uuid.dart';

class NearbyHelpScreen extends ConsumerWidget {
  const NearbyHelpScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final uid = ref.watch(currentUserProvider.select((user) => user?.uid));
    if (uid == null) {
      return const Scaffold(
          body: Center(child: Text('Sign in to open Nearby Help.')));
    }
    return _NearbyHelpAccountView(key: ValueKey(uid), uid: uid);
  }
}

class _NearbyHelpAccountView extends ConsumerStatefulWidget {
  const _NearbyHelpAccountView({super.key, required this.uid});

  final String uid;

  @override
  ConsumerState<_NearbyHelpAccountView> createState() =>
      _NearbyHelpAccountViewState();
}

class _NearbyHelpAccountViewState
    extends ConsumerState<_NearbyHelpAccountView> {
  late final Timer _timer;
  late final AppLifecycleListener _lifecycle;
  Map<String, dynamic>? _data;
  NearbyHelpAvailability? _cachedAvailability;
  String? _refreshError;
  String? _actionError;
  String? _notice;
  bool _busy = false;
  bool _loading = false;
  int _loadId = 0;
  String? _pilotRequestId;
  DateTime? _pilotRequestAt;

  bool get _ownsScreen =>
      mounted && FirebaseAuth.instance.currentUser?.uid == widget.uid;
  bool get _ready => !_busy;
  bool get _fresh => _data != null && _refreshError == null;
  bool get _dispatchPaused =>
      _data?['dispatchEnabled'] == false ||
      GuardianBackend.directDownload && _data?['staffedPilot'] != true;

  Future<void> _askNearby() => _act(() async {
        final now = DateTime.now();
        if (_pilotRequestAt == null ||
            now.difference(_pilotRequestAt!) >= NearbyHelpService.retryWindow) {
          _pilotRequestAt = now;
          _pilotRequestId = const Uuid().v4();
        }
        final position = await NearbyHelpService.currentPosition();
        if (!_ownsScreen || _dispatchPaused) return;
        await NearbyHelpService.request(_pilotRequestId!, position,
            expectedOwner: widget.uid,
            startedAt: _pilotRequestAt!,
            pilotConsent: true);
        _pilotRequestId = null;
        _pilotRequestAt = null;
        if (_ownsScreen)
          setState(() => _notice = 'Server received your request.');
      }, requiresFresh: true);

  @override
  void initState() {
    super.initState();
    ref.listenManual(
      nearbyHelpOptOutsProvider.select((queue) => queue.pendingCount),
      (previous, count) {
        if ((previous ?? 0) == 0 || count != 0) return;
        scheduleMicrotask(() {
          if (!_ownsScreen) return;
          _loadId++;
          setState(() {
            _loading = false;
            _forgetAvailability();
          });
          unawaited(_refresh(duringAction: true));
        });
      },
    );
    unawaited(_restoreAvailability());
    unawaited(_refresh());
    _lifecycle = AppLifecycleListener(onResume: _refreshIfVisible);
    _timer =
        Timer.periodic(const Duration(seconds: 15), (_) => _refreshIfVisible());
  }

  void _refreshIfVisible() {
    if (_ownsScreen &&
        (ModalRoute.of(context)?.isCurrent ?? false) &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
      unawaited(_refresh());
    }
  }

  Future<void> _restoreAvailability() async {
    final entry = await NearbyHelpAvailabilityCache.restore(widget.uid);
    if (_ownsScreen && _data == null && entry != null) {
      setState(() => _cachedAvailability = entry);
    }
  }

  void _saveAvailability(Map<String, dynamic> data) {
    if (ref.read(nearbyHelpOptOutsProvider).pendingCount != 0) return;
    final entry = NearbyHelpAvailability.fromValues(
        data['availabilityId'], data['availableUntil']);
    unawaited(NearbyHelpAvailabilityCache.save(widget.uid, entry));
  }

  @override
  void dispose() {
    _timer.cancel();
    _lifecycle.dispose();
    super.dispose();
  }

  String _message(Object error) => switch (error) {
        FirebaseFunctionsException(
          code: 'permission-denied',
          details: {'reason': 'nearby-invite-required'},
        ) =>
          'Nearby Help is invite-only. Sign in with an invited pilot account.',
        FirebaseFunctionsException(
          code: 'permission-denied',
          message: 'Nearby Help is available to invited pilot accounts.',
        ) =>
          'Nearby Help is invite-only. Sign in with an invited pilot account.',
        FirebaseFunctionsException(:final code, :final message) => switch (
              code) {
            'internal' ||
            'unavailable' ||
            'deadline-exceeded' ||
            'unknown' =>
              'Could not confirm the update. Check your connection and try again.',
            _ => message ?? 'Nearby Help is unavailable.',
          },
        FormatException(:final message) => message,
        _ =>
          'Could not complete that action. Check your location and connection.',
      };

  Future<void> _refresh({bool duringAction = false}) async {
    if (!_ownsScreen || _loading || (_busy && !duringAction)) return;
    final loadId = ++_loadId;
    setState(() => _loading = true);
    try {
      final data = await NearbyHelpService.list(widget.uid);
      if (_ownsScreen && loadId == _loadId) {
        _saveAvailability(data);
        setState(() {
          _data = data;
          _cachedAvailability = null;
          _refreshError = null;
        });
      }
    } catch (error) {
      if (_ownsScreen && loadId == _loadId) {
        setState(() => _refreshError = _message(error));
      }
    } finally {
      if (_ownsScreen && loadId == _loadId) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _act(Future<void> Function() action,
      {bool requiresFresh = false}) async {
    if (!_ownsScreen || _busy || (requiresFresh && !_fresh)) return;
    // Discard any background refresh so it cannot overwrite the post-action snapshot.
    _loadId++;
    setState(() {
      _busy = true;
      _loading = false;
      _actionError = null;
      _notice = null;
    });
    try {
      await action();
    } catch (error) {
      if (_ownsScreen) setState(() => _actionError = _message(error));
    } finally {
      if (_ownsScreen) {
        await _refresh(duringAction: true);
        if (_ownsScreen) setState(() => _busy = false);
      }
    }
  }

  void _forgetAvailability() {
    _cachedAvailability = null;
    final data = _data;
    if (data == null) return;
    _data = {
      ...data,
      'availableUntil': null,
      'availabilityId': null,
      'requests': ((data['requests'] as List?) ?? [])
          .where((item) => item['invitedCount'] != null)
          .toList(),
    };
  }

  Future<void> _toggle(bool available) => _act(() async {
        final optOuts = ref.read(nearbyHelpOptOutsProvider);
        if (!optOuts.isReady || optOuts.pendingCount != 0) return;
        final id = _data == null
            ? _cachedAvailability?.id
            : _data!['availabilityId'] as String?;
        if (!available && id != null) {
          await optOuts.enqueue(widget.uid, id);
          if (_ownsScreen) setState(_forgetAvailability);
          return;
        }
        final result = await NearbyHelpService.setAvailable(available,
            expectedOwner: widget.uid);
        if (!_ownsScreen) return;
        setState(() {
          _data = {
            ...?_data,
            'availableUntil': result.expiresAt,
            'availabilityId': result.availabilityId,
            if (!available)
              'requests': ((_data?['requests'] as List?) ?? [])
                  .where((item) => item['invitedCount'] != null)
                  .toList(),
          };
          _cachedAvailability = null;
          if (available && !result.pushEnabled) {
            _notice =
                'Push alerts are unavailable. Check Guardian’s notification settings, or keep this screen open to see new requests.';
          }
        });
        _saveAvailability(_data!);
      }, requiresFresh: available);

  Future<void> _showParticipantActions(String id, {String? participant}) async {
    final action = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Participant safety'),
        children: [
          for (final reason in const {
            'unsafe-conduct': 'Report unsafe conduct',
            'false-alert': 'Report a false alert',
            'other': 'Report another concern',
            'block': 'Block future matching',
          }.entries)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, reason.key),
              child: Text(reason.value),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
    if (!_ownsScreen || action == null) return;
    final block = action == 'block';
    await _act(() async {
      await NearbyHelpService.submitConcern(id, widget.uid,
          action: block ? 'block' : 'report',
          participant: participant,
          reason: block ? null : action);
      if (_ownsScreen) {
        setState(() => _notice = block
            ? 'Participant blocked for future matching and directions.'
            : 'Your report was received.');
      }
    }, requiresFresh: true);
  }

  @override
  Widget build(BuildContext context) {
    final user = FirebaseAuth.instance.currentUser;
    final closures = ref.watch(nearbyHelpClosuresProvider);
    final optOuts = ref.watch(nearbyHelpOptOutsProvider);
    if (user == null || user.uid != widget.uid) {
      return const Scaffold(
          body: Center(child: Text('Sign in to open Nearby Help.')));
    }
    final account = FirebaseAuth.instance.currentUser;
    final current = account?.uid == widget.uid ? account! : user;
    final verified = current.emailVerified || current.phoneNumber != null;
    final number = ref.watch(
        sosSettingsProvider.select((settings) => settings.emergencyNumber));
    final now = DateTime.now().millisecondsSinceEpoch;
    final cached = _data == null ? _cachedAvailability : null;
    final expiresAt =
        _data == null ? cached?.expiresAt : _data!['availableUntil'] as int?;
    final optOutPending = optOuts.pendingCount != 0;
    final available = expiresAt != null && expiresAt > now && !optOutPending;
    final optOutNotice = optOuts.hasUnsaved
        ? 'Turning off availability is pending. Keep Guardian open while it retries.'
        : 'Turning off availability is pending. Firebase may still show you as available until it confirms the update.';
    final refreshError = _refreshError;
    final refreshWarning = _data == null
        ? refreshError
        : '$refreshError Showing the last confirmed update.';
    final requests = ((_data?['requests'] as List?) ?? [])
        .cast<Map>()
        .where((item) =>
            (item['expiresAt'] as int) > now &&
            (available || item['invitedCount'] != null))
        .toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Nearby Help'),
        actions: [
          IconButton(
            tooltip: 'Refresh requests',
            onPressed: _ready && !_loading ? () => _refresh() : null,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          ListTile(
            leading: const Icon(Icons.storefront_outlined),
            title: const Text('Verified staffed places'),
            onTap: () => context.push(Routes.staffedPlaces),
          ),
          if (_fresh && !_dispatchPaused && _data?['staffedPilot'] == true) ...[
            const Text(
                'Shares your approximate area with eligible responders. Meet at staffed public places only.'),
            FilledButton(
              onPressed: _ready && verified ? _askNearby : null,
              child: const Text('Ask Nearby Help'),
            ),
          ],
          if (!verified && current.email != null)
            Card(
              margin: const EdgeInsets.only(bottom: 12),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.mark_email_read_outlined,
                        color: Theme.of(context).colorScheme.primary),
                    const SizedBox(height: 8),
                    Text('Verify your email',
                        style: Theme.of(context).textTheme.titleLarge),
                    const SizedBox(height: 4),
                    const Text(
                        'Open the verification link in your inbox before requesting Nearby Help or volunteering.'),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        FilledButton(
                          onPressed: !_ready
                              ? null
                              : () => _act(() async {
                                    await current.sendEmailVerification();
                                    if (_ownsScreen) {
                                      setState(() => _notice =
                                          'Check your inbox for the verification email.');
                                    }
                                  }),
                          child: const Text('Send verification email'),
                        ),
                        OutlinedButton(
                          onPressed: !_ready
                              ? null
                              : () => _act(() async {
                                    await current.reload();
                                    if (!_ownsScreen) return;
                                    final refreshed =
                                        FirebaseAuth.instance.currentUser!;
                                    await refreshed.getIdToken(true);
                                    if (_ownsScreen) {
                                      setState(() => _notice = refreshed
                                              .emailVerified
                                          ? 'Email verified.'
                                          : 'Open the link in your verification email first.');
                                    }
                                  }),
                          child: const Text('Check verification'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Available to help'),
            subtitle: const Text(
                GuardianBackend.directDownload
                    ? 'Uses your verified duty location for matching for 15 minutes.'
                    : 'Shares your current location with Guardian for matching for 15 minutes.'),
            value: available,
            onChanged: _ready &&
                    optOuts.isReady &&
                    !optOutPending &&
                    (available || (_fresh && verified && !_dispatchPaused))
                ? _toggle
                : null,
          ),
          if (optOutPending)
            Semantics(
              container: true,
              liveRegion: true,
              label: optOutNotice,
              excludeSemantics: true,
              child: Text(optOutNotice),
            ),
          if (cached != null && available)
            Semantics(
              container: true,
              liveRegion: true,
              label:
                  'Showing your last confirmed availability. You can turn it off here.',
              excludeSemantics: true,
              child: const Text(
                  'Showing your last confirmed availability. You can turn it off here.'),
            ),
          if (available)
            TextButton(
              onPressed: _ready && _fresh && !_dispatchPaused && optOuts.isReady
                  ? () => _toggle(true)
                  : null,
              child: const Text(GuardianBackend.directDownload
                  ? 'Renew availability'
                  : 'Update location and renew availability'),
            ),
          const Divider(),
          const Text(
              'If you accept, call emergency services when safe. Meet other helpers in a public place and avoid confrontation.'),
          TextButton.icon(
            onPressed: () => dialLocalEmergencyNumber(
              context,
              savedNumber: number,
              openDialer: (number) =>
                  SosService.instance.callEmergencyServices(number: number),
            ),
            icon: const Icon(Icons.call),
            label: Text(emergencyCallLabel(number)),
          ),
          if (number.isNotEmpty)
            TextButton(
              onPressed: () => dialLocalEmergencyNumber(
                context,
                savedNumber: '',
                openDialer: (number) =>
                    SosService.instance.callEmergencyServices(number: number),
              ),
              child: const Text('Use another local number'),
            ),
          const SizedBox(height: 16),
          if (_busy || (_data == null && refreshError == null))
            const LinearProgressIndicator(),
          if (_notice != null) Text(_notice!),
          if (_dispatchPaused)
            const Text(
                'Nearby Help dispatch is paused. You can still manage existing requests.'),
          if (refreshError != null && refreshWarning != null)
            Semantics(
              container: true,
              liveRegion: true,
              label: refreshWarning,
              excludeSemantics: true,
              child: Text(refreshWarning,
                  style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
          if (_actionError != null)
            Text(_actionError!,
                style: TextStyle(color: Theme.of(context).colorScheme.error)),
          if (_fresh && !_dispatchPaused && !optOutPending && requests.isEmpty)
            Semantics(
              container: true,
              liveRegion: true,
              label: 'No active requests',
              excludeSemantics: true,
              child: const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Text('No active requests'),
              ),
            ),
          for (final item in requests) _requestCard(item, closures),
        ],
      ),
    );
  }

  Widget _requestCard(Map item, NearbyHelpPendingActions closures) {
    final id = item['id'] as String;
    final accepted = item['accepted'] as bool;
    final count = item['helperCount'] as int;
    final activeCount = item['activeHelperCount'] as int?;
    final invited = item['invitedCount'] as int?;
    final area = item['approximateArea'];
    final requestKey = item['requestKey'] as String?;
    final closing = requestKey != null && closures.contains(requestKey);
    final participants = (item['acceptedParticipants'] as List? ?? const [])
        .whereType<String>()
        .toList();

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(invited == null ? 'Nearby SOS request' : 'Your SOS request'),
            const SizedBox(height: 8),
            if (area is Map)
              TextButton(
                onPressed: _ready && _fresh
                    ? () async {
                        final uri = Uri.https('www.google.com', '/maps/@', {
                          'api': '1',
                          'map_action': 'map',
                          'center': '${area['latitude']},${area['longitude']}',
                          'zoom': '14',
                        });
                        if (!await launchUrl(uri) && mounted) {
                          setState(() => _actionError =
                              'Could not open the approximate area.');
                        }
                      }
                    : null,
                child: const Text('View approximate area in Google Maps'),
              ),
            if (invited != null)
              Text(invited == 0
                  ? 'No available helpers were found nearby.'
                  : '$count accepted out of $invited matched helpers.'),
            if (invited != null)
              Text(
                  'Open until ${TimeOfDay.fromDateTime(DateTime.fromMillisecondsSinceEpoch(item['expiresAt'] as int)).format(context)}. Safety remains unconfirmed after expiry.'),
            if (!closing &&
                _fresh &&
                invited != null &&
                count > 0 &&
                activeCount != null)
              _requesterAvailability(activeCount),
            if (!closing && _fresh && invited != null)
              for (final (index, participant) in participants.indexed)
                TextButton(
                  onPressed: _ready
                      ? () =>
                          _showParticipantActions(id, participant: participant)
                      : null,
                  child: Text('Safety options for helper ${index + 1}'),
                ),
            if (invited == null)
              TextButton(
                onPressed:
                    _ready && _fresh ? () => _showParticipantActions(id) : null,
                child: const Text('Safety options for requester'),
              ),
            if (closing)
              const Text('Closure pending. Helpers may still see this request.')
            else if (invited != null &&
                requestKey != null &&
                SosService.instance.activeAlert?.id != requestKey)
              Wrap(
                children: [
                  if (_data?['staffedPilot'] == true)
                    TextButton(
                      onPressed: _ready && _fresh
                          ? () => _act(() => NearbyHelpService.close(requestKey,
                              expectedOwner: widget.uid, requesterSafe: true))
                          : null,
                      child: const Text('I’m safe'),
                    ),
                  if (_data?['staffedPilot'] == true &&
                      item['extended'] != true)
                    TextButton(
                      onPressed: _ready && _fresh
                          ? () => _act(() =>
                              NearbyHelpService.extend(requestKey, widget.uid))
                          : null,
                      child: const Text('Extend 5 minutes'),
                    ),
                  TextButton(
                    onPressed: () => closures.enqueue(widget.uid, requestKey),
                    child: const Text('Close nearby request'),
                  ),
                ],
              ),
            if (invited == null && !accepted)
              FilledButton(
                onPressed: _ready && _fresh
                    ? () => _act(() => NearbyHelpService.accept(id, widget.uid),
                        requiresFresh: true)
                    : null,
                child: const Text('I can help safely'),
              ),
            if (accepted)
              const Text(
                  'You accepted. The request stays open. Coordinate only at a staffed public place.'),
            if (accepted)
              TextButton(
                onPressed: _ready
                    ? () =>
                        _act(() => NearbyHelpService.withdraw(id, widget.uid))
                    : null,
                child: const Text('Withdraw'),
              ),
          ],
        ),
      ),
    );
  }

  Widget _requesterAvailability(int count) {
    final status = switch (count) {
      0 => 'No accepted helpers are currently available nearby.',
      1 => '1 accepted helper is currently available nearby.',
      _ => '$count accepted helpers are currently available nearby.',
    };
    const detail = 'The request remains open. Only you can mark yourself safe.';
    return Semantics(
      container: true,
      liveRegion: true,
      label: '$status $detail',
      excludeSemantics: true,
      child: Text('$status $detail'),
    );
  }
}
