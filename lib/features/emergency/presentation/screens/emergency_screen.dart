/*
 * Guardian 2.0 - Women's Safety App
 * © 2025 All Rights Reserved - Kunal Singh
 *
 * Emergency Screen - SOS trigger with countdown
 */

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:guardian/app/routes.dart';
import 'package:guardian/core/providers/auth_provider.dart';
import 'package:guardian/core/services/nearby_help_service.dart';
import 'package:guardian/core/services/nearby_help_request_cache.dart';
import 'package:guardian/core/services/sos_service.dart';
import 'package:guardian/core/services/nearby_help_pending_actions.dart';
import 'package:guardian/app/theme/app_theme.dart';
import 'package:guardian/core/providers/emergency_provider.dart';
import 'package:guardian/core/providers/sos_settings_provider.dart';
import 'package:guardian/core/providers/contacts_provider.dart';
import 'package:guardian/features/contacts/presentation/screens/circle_screen.dart';
import 'package:guardian/core/services/guardian_backend.dart';
import 'offline_help_card.dart';
import 'package:guardian/core/providers/sos_trigger_provider.dart';
import 'package:guardian/core/services/sos_sound_service.dart';
import 'package:guardian/core/utils/validation_utils.dart';
import 'package:guardian/core/widgets/emergency_number_picker.dart';
import 'package:url_launcher/url_launcher.dart';

class EmergencyScreen extends ConsumerStatefulWidget {
  const EmergencyScreen({super.key});

  @override
  ConsumerState<EmergencyScreen> createState() => _EmergencyScreenState();
}

class _EmergencyScreenState extends ConsumerState<EmergencyScreen> {
  Timer? _countdownTimer;
  Object? _activeHold;
  late final EmergencyNotifier _emergency;
  late int _countdown;
  bool _isHolding = false;
  bool _refreshingLocation = false;

  @override
  void initState() {
    super.initState();
    _emergency = ref.read(emergencyProvider.notifier);
    // Initialize shake detection
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.read(sosTriggerProvider);
    });
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    final hold = _activeHold;
    if (hold != null) {
      scheduleMicrotask(() => _emergency.cancelHoldCountdown(hold));
    }
    super.dispose();
  }

  void _startHold() {
    final hold = _emergency.startHoldCountdown();
    if (hold == null) return;
    _countdownTimer?.cancel();
    _activeHold = hold;
    ref.read(sosTriggerProvider.notifier).resetTapCount();
    final settings = ref.read(sosSettingsProvider);

    // Haptic feedback
    if (settings.vibrationEnabled) {
      HapticFeedback.mediumImpact();
    }

    setState(() {
      _isHolding = true;
      _countdown = ref.read(emergencyProvider).countdownSeconds;
    });

    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!_emergency.isHoldCountdown(hold)) {
        timer.cancel();
        _activeHold = null;
        setState(() => _isHolding = false);
        return;
      }
      if (_countdown > 1) {
        setState(() => _countdown--);
        _emergency.updateCountdown(_countdown);
        // Haptic tick
        if (settings.vibrationEnabled) {
          HapticFeedback.lightImpact();
        }
        // Sound beep
        if (settings.soundEnabled) {
          SosSoundService.instance.playCountdownBeep();
        }
      } else {
        timer.cancel();
        _activeHold = null;
        // Heavy haptic for trigger
        if (settings.vibrationEnabled) {
          HapticFeedback.heavyImpact();
        }
        // Alarm sound on activation
        if (settings.soundEnabled) {
          SosSoundService.instance.playSOSActivation();
        }
        // Trigger emergency
        _emergency.triggerEmergency();
        setState(() => _isHolding = false);
      }
    });
  }

  void _cancelHold() {
    _countdownTimer?.cancel();
    final hold = _activeHold;
    _activeHold = null;
    if (hold != null) _emergency.cancelHoldCountdown(hold);
    final settings = ref.read(sosSettingsProvider);
    setState(() {
      _isHolding = false;
      _countdown = settings.countdownSeconds;
    });
  }

  Future<void> _cancelEmergency({required bool markedSafe}) async {
    await ref.read(emergencyProvider.notifier).cancelEmergency(markedSafe: markedSafe);
    if (!mounted || ref.read(emergencyProvider).state != SosState.idle) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(
      content: Text('SOS stopped on this device. Check Circle or earlier Nearby '
          'Help requests for closure confirmation.'),
    ));
  }

  Future<void> _openEmergencyDialer(String number) => dialLocalEmergencyNumber(
        context,
        savedNumber: number,
        openDialer: (number) =>
            SosService.instance.callEmergencyServices(number: number),
      );

  Future<void> _copyText(String value, String label) async {
    try {
      await Clipboard.setData(ClipboardData(text: value));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content:
                  Text('$label copied. Paste it into a message to share it.')),
        );
      }
    } catch (_) {
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(label),
          content: SelectableText(value),
          actions: [
            TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Done')),
          ],
        ),
      );
    }
  }

  Future<void> _refreshLocation() async {
    setState(() => _refreshingLocation = true);
    final found = await _emergency.refreshLocation();
    if (!mounted) return;
    setState(() => _refreshingLocation = false);
    if (!found) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text(
                'Could not update location. Check device location and permissions.')),
      );
    }
  }

  Future<void> _openLocation(String link) async {
    try {
      if (await launchUrl(Uri.parse(link),
          mode: LaunchMode.externalApplication)) {
        return;
      }
    } catch (_) {
      // Copying still works when the Maps link cannot be opened.
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text(
                'Could not open Google Maps. You can copy the location link.')),
      );
    }
  }

  Future<void> _contactByText(
      ContactAlertStatus item, bool canOpenTexts) async {
    final service = SosService.instance;
    final alertId = service.activeAlert?.id;
    if (canOpenTexts && await service.openEmergencyMessage(item.contact)) {
      return;
    }
    final message = service.emergencyMessage();
    if (mounted && service.activeAlert?.id == alertId && message != null) {
      await _copyText(message, 'SOS text for ${item.contact.phone}');
    }
  }

  @override
  Widget build(BuildContext context) {
    final emergencyState = ref.watch(emergencyProvider);
    final trigger = ref.read(sosTriggerProvider.notifier);
    final tapCount =
        ref.watch(sosTriggerProvider.select((state) => state.tapCount));
    final closures = ref.watch(nearbyHelpClosuresProvider);
    final contacts = ref.watch(contactsProvider).contacts;
    final emergencyNumber = ref.watch(
        sosSettingsProvider.select((settings) => settings.emergencyNumber));
    final isActive = emergencyState.isActive ||
        emergencyState.state == SosState.triggering ||
        emergencyState.state == SosState.resolving;
    final sending = emergencyState.state == SosState.triggering;
    final stopping = emergencyState.state == SosState.resolving;
    final deliveries = emergencyState.sosAlert?.contactStatuses ?? [];
    final nearby = emergencyState.sosAlert?.nearbyHelp;
    final circleSos = emergencyState.sosAlert?.circleSos;
    final alertId = emergencyState.sosAlert?.id;
    final owner = ref.watch(currentUserProvider.select((user) => user?.uid));
    final location = emergencyState.currentLocation;
    final locationLink = emergencyState.sosAlert?.locationLink ?? '';
    final canOpenTexts = !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS);
    final confirmedTexts = deliveries.where((item) => item.smsSent).length;

    return Scaffold(
      backgroundColor: isActive ? AppColors.sos : null,
      appBar: AppBar(
        title: const Text('Emergency'),
        backgroundColor: isActive ? AppColors.sos : null,
        foregroundColor: isActive ? Colors.white : null,
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (closures.pendingCount > 0)
                ListTile(
                  leading: const Icon(Icons.cloud_sync_outlined),
                  title: const Text('Nearby Help closure pending'),
                  subtitle: Text(closures.hasUnsaved
                      ? 'Keep Guardian open while it retries. This update could not be saved to your device.'
                      : 'Helpers may still see the request until Guardian reconnects.'),
                  trailing: TextButton(
                      onPressed: closures.flush, child: const Text('Retry')),
                ),
              if (!isActive) ...[
                TextButton.icon(
                  onPressed: () => openOfflineHelpCard(context),
                  icon: const Icon(Icons.chat_outlined),
                  label: const Text('Show this screen for help'),
                ),
                if (emergencyNumber.isEmpty)
                  FilledButton.icon(
                    onPressed: () => _openEmergencyDialer(indiaEmergencyNumber),
                    icon: const Icon(Icons.call),
                    label: const Text('Call 112 (India)'),
                  ),
                TextButton.icon(
                  onPressed: () => _openEmergencyDialer(emergencyNumber),
                  icon: const Icon(Icons.call),
                  label: Text(emergencyCallLabel(emergencyNumber)),
                ),
                if (emergencyNumber.isNotEmpty)
                  TextButton(
                    onPressed: () => _openEmergencyDialer(''),
                    child: const Text('Use another local number'),
                  ),
                if (owner != null && emergencyState.state != SosState.countdown)
                  _RecoveredNearbyRequests(key: ValueKey(owner), owner: owner),
              ],
              if (isActive) ...[
                // Active Emergency State
                const SizedBox(height: 40),
                const Icon(
                  Icons.warning_rounded,
                  size: 80,
                  color: Colors.white,
                ),
                const SizedBox(height: 24),
                Text(
                  stopping
                      ? 'STOPPING SOS'
                      : sending
                          ? 'STARTING SOS'
                          : 'EMERGENCY ACTIVE',
                  style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                      ),
                ),
                const SizedBox(height: 16),
                if (deliveries.isNotEmpty)
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      SosService.supportsAutomaticSms
                          ? 'Phone confirmed sending $confirmedTexts of ${deliveries.length} contact texts'
                          : 'Send contact texts manually',
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(
                            color: Colors.white70,
                          ),
                    ),
                  ),
                if (sending || stopping) const LinearProgressIndicator(),
                if (circleSos != null)
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      switch (circleSos) {
                        CircleSosStatus.sending =>
                          'Opening your private Circle SOS…',
                        CircleSosStatus.open =>
                          'Circle SOS is open. Waiting for an accurate location.',
                        CircleSosStatus.locationShared =>
                          'Circle SOS is open and your contact can see your location.',
                        CircleSosStatus.expired =>
                          'This Circle SOS has expired. Send a text or use the emergency dialer if you still need help.',
                        CircleSosStatus.unconfirmed =>
                          'Circle SOS could not be confirmed. Check Guardian Circle or send a text.',
                      },
                      style: const TextStyle(color: Colors.white),
                    ),
                  ),
                if (owner != null &&
                    alertId != null &&
                    !sending &&
                    !stopping &&
                    circleSos != CircleSosStatus.sending)
                  TextButton.icon(
                    style: TextButton.styleFrom(foregroundColor: Colors.white),
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => CircleScreen(
                          initialKind: 'sos',
                          sosId: alertId,
                        ),
                      ),
                    ),
                    icon: const Icon(Icons.people_outline),
                    label: Text(circleSos == CircleSosStatus.open ||
                            circleSos == CircleSosStatus.locationShared ||
                            circleSos == CircleSosStatus.expired
                        ? 'View Circle SOS'
                        : 'Send Guardian Circle alert'),
                  ),
                const SizedBox(height: 24),
                Row(
                  children: [
                    Expanded(
                      child: ElevatedButton.icon(
                        onPressed: () => _openEmergencyDialer(
                            emergencyNumber.isEmpty
                                ? indiaEmergencyNumber
                                : emergencyNumber),
                        style: ElevatedButton.styleFrom(
                          backgroundColor:
                              const Color.fromRGBO(255, 255, 255, 0.2),
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 16),
                        ),
                        icon: const Icon(Icons.local_police),
                        label: Text(emergencyNumber.isEmpty
                            ? 'Call 112 (India)'
                            : 'Call $emergencyNumber'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: ElevatedButton.icon(
                        onPressed: locationLink.isEmpty
                            ? (sending || stopping || _refreshingLocation
                                ? null
                                : _refreshLocation)
                            : () => _copyText(locationLink, 'Location link'),
                        style: ElevatedButton.styleFrom(
                          backgroundColor:
                              const Color.fromRGBO(255, 255, 255, 0.2),
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 16),
                        ),
                        icon: const Icon(Icons.share_location),
                        label: Text(locationLink.isNotEmpty
                            ? 'Copy location link'
                            : _refreshingLocation
                                ? 'Getting location…'
                                : 'Get location'),
                      ),
                    ),
                  ],
                ),
                if (emergencyNumber.isNotEmpty &&
                    emergencyNumber != indiaEmergencyNumber)
                  TextButton(
                    onPressed: () => _openEmergencyDialer(indiaEmergencyNumber),
                    style: TextButton.styleFrom(foregroundColor: Colors.white),
                    child: const Text('Call 112 (India)'),
                  ),
                TextButton(
                  onPressed: () => _openEmergencyDialer(''),
                  style: TextButton.styleFrom(foregroundColor: Colors.white),
                  child: const Text('Use another local number'),
                ),

                const SizedBox(height: 16),
                OutlinedButton(
                  onPressed: stopping ? null : () => _cancelEmergency(markedSafe: !sending),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.white,
                    side: const BorderSide(color: Colors.white, width: 2),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 32, vertical: 16),
                  ),
                  child: Text(stopping
                      ? 'Stopping SOS…'
                      : sending
                          ? 'Cancel SOS'
                          : "I'm Safe - Cancel"),
                ),
                if (stopping)
                  const Text('Any texts already started may finish.',
                      style: TextStyle(color: Colors.white)),
                const SizedBox(height: 16),
                ListTile(
                  title: const Text('Nearby Help'),
                  subtitle: !stopping &&
                          owner != null &&
                          alertId != null &&
                          (nearby == NearbyHelpStatus.sent ||
                              nearby == NearbyHelpStatus.noHelpers)
                      ? _NearbyHelpProgress(
                          key: ValueKey((owner, alertId)),
                          owner: owner,
                          requestId: alertId,
                          initiallyMatched: nearby == NearbyHelpStatus.sent,
                        )
                      : Text(switch (nearby) {
                          NearbyHelpStatus.sending => location == null
                              ? 'Getting your location to look for nearby helpers...'
                              : 'Looking for nearby helpers...',
                          NearbyHelpStatus.retrying =>
                            'Request unconfirmed. Guardian will retry while this SOS is active.',
                          NearbyHelpStatus.rateLimited =>
                            'Nearby Help is temporarily limited after a recent request. Guardian will retry while this SOS is active.',
                          NearbyHelpStatus.expired =>
                            'Automatic retries ended. Tap Retry if you still need nearby help.',
                          NearbyHelpStatus.sent ||
                          NearbyHelpStatus.noHelpers =>
                            'Nearby Help request created.',
                          NearbyHelpStatus.failed =>
                            'Request could not be confirmed. Check location and internet access.',
                          _ =>
                            'Sign in to request help from nearby volunteers.',
                        }),
                  trailing: !stopping &&
                          (nearby == NearbyHelpStatus.failed ||
                              nearby == NearbyHelpStatus.retrying ||
                              nearby == NearbyHelpStatus.rateLimited ||
                              nearby == NearbyHelpStatus.expired)
                      ? TextButton(
                          onPressed: ref
                              .read(emergencyProvider.notifier)
                              .retryNearbyHelp,
                          child: const Text('Retry'),
                        )
                      : null,
                  onTap: () => context.push(Routes.nearbyHelp),
                ),
                if (emergencyState.errorMessage != null)
                  Text(emergencyState.errorMessage!,
                      style: const TextStyle(color: Colors.white)),
                if (emergencyState.sosAlert != null)
                  Card(
                    color: const Color.fromRGBO(255, 255, 255, 0.15),
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (deliveries.isEmpty)
                            const Text('No emergency contacts configured',
                                style: TextStyle(color: Colors.white)),
                          for (final item in deliveries)
                            ListTile(
                              title: Text(item.contact.name,
                                  style: const TextStyle(color: Colors.white)),
                              subtitle: Text(
                                item.pending
                                    ? 'Sending…'
                                    : item.smsSent
                                        ? 'Phone confirmed sending the text.'
                                        : item.error ??
                                            (canOpenTexts
                                                ? 'Open a text and send the alert.'
                                                : 'Copy the alert and send it using your phone.'),
                                style: const TextStyle(color: Colors.white70),
                              ),
                              trailing: stopping ||
                                      item.pending ||
                                      item.smsSent ||
                                      ValidationUtils.normalizeSmsRecipient(
                                              item.contact.phone) ==
                                          null
                                  ? null
                                  : TextButton(
                                      style: TextButton.styleFrom(
                                          foregroundColor: Colors.white),
                                      onPressed: () =>
                                          _contactByText(item, canOpenTexts),
                                      child: Text(canOpenTexts
                                          ? 'Open text'
                                          : 'Copy SOS text'),
                                    ),
                            ),
                        ],
                      ),
                    ),
                  ),

                if (location != null && locationLink.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  Card(
                    color: const Color.fromRGBO(255, 255, 255, 0.15),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Row(
                        children: [
                          const Icon(Icons.gps_fixed,
                              color: Colors.white, size: 20),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  'Last recorded location',
                                  style: TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.bold),
                                ),
                                Text(
                                  '${MaterialLocalizations.of(context).formatMediumDate(location.timestamp.toLocal())}, '
                                  '${TimeOfDay.fromDateTime(location.timestamp.toLocal()).format(context)}. '
                                  'Accuracy about ${location.accuracy.ceil()} m.',
                                  style: const TextStyle(
                                      color: Colors.white70, fontSize: 12),
                                ),
                                Wrap(children: [
                                  TextButton(
                                      onPressed: () =>
                                          _openLocation(locationLink),
                                      child: const Text('Open in Maps')),
                                  TextButton(
                                      onPressed: _refreshingLocation ||
                                              sending ||
                                              stopping
                                          ? null
                                          : _refreshLocation,
                                      child: Text(_refreshingLocation
                                          ? 'Updating…'
                                          : 'Update location')),
                                ]),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ] else if (emergencyState.state == SosState.error) ...[
                // Error State
                const SizedBox(height: 40),
                const Icon(
                  Icons.error_outline,
                  size: 80,
                  color: AppColors.sos,
                ),
                const SizedBox(height: 24),
                Text(
                  'Error',
                  style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                        color: AppColors.sos,
                        fontWeight: FontWeight.bold,
                      ),
                ),
                const SizedBox(height: 16),
                Text(
                  emergencyState.errorMessage ?? 'Something went wrong',
                  style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                        color: Colors.grey[700],
                      ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 32),
                ElevatedButton(
                  onPressed: () {
                    ref.read(emergencyProvider.notifier).clearError();
                  },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 32, vertical: 16),
                  ),
                  child: const Text('Try Again'),
                ),
              ] else if (emergencyState.countdownSource case final source?) ...[
                const Icon(Icons.emergency, size: 56, color: AppColors.sos),
                const SizedBox(height: 16),
                Text(
                    switch (source) {
                      SosTriggerSource.loudSound => 'Loud sound detected',
                      SosTriggerSource.impact => 'Phone drop detected',
                      _ => 'SOS requested',
                    },
                    style: Theme.of(context).textTheme.headlineSmall),
                const SizedBox(height: 12),
                Semantics(
                  liveRegion: true,
                  child: Text(
                      'Sending SOS in ${emergencyState.countdownSeconds} seconds'),
                ),
                const SizedBox(height: 24),
                FilledButton(
                  onPressed:
                      ref.read(emergencyProvider.notifier).cancelCountdown,
                  child: const Text('Cancel countdown'),
                ),
              ] else ...[
                // Normal State
                Text(
                  'Emergency Mode',
                  style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                ),
                const SizedBox(height: 8),
                Text(
                  GuardianBackend.directDownload
                      ? 'Hold SOS or tap it three times to start a countdown. You can then choose who to alert.'
                      : 'Hold SOS or tap it three times to contact your emergency contacts and request nearby help when signed in.',
                  style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                        color: Colors.grey,
                      ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 48),

                // Large SOS Button with Countdown
                GestureDetector(
                  onTap: () => trigger.registerTap(surface: this),
                  onLongPressStart: (_) => _startHold(),
                  onLongPressEnd: (_) {
                    if (_isHolding && _countdown > 0) {
                      _cancelHold();
                    }
                  },
                  onLongPressCancel: () {
                    if (_isHolding) _cancelHold();
                  },
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 200),
                    width: _isHolding ? 220 : 200,
                    height: _isHolding ? 220 : 200,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color:
                          _isHolding ? const Color(0xFF98313A) : AppColors.sos,
                      boxShadow: [
                        BoxShadow(
                          color: _isHolding ? AppColors.sos : AppColors.sosGlow,
                          blurRadius: _isHolding ? 60 : 40,
                          spreadRadius: _isHolding ? 25 : 15,
                        ),
                      ],
                    ),
                    child: Center(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          if (_isHolding) ...[
                            Text(
                              '$_countdown',
                              style: Theme.of(context)
                                  .textTheme
                                  .displayLarge
                                  ?.copyWith(
                                    color: Colors.white,
                                    fontWeight: FontWeight.bold,
                                  ),
                            ),
                            const Text(
                              'Release to cancel',
                              style: TextStyle(
                                  color: Colors.white70, fontSize: 12),
                            ),
                          ] else ...[
                            const Icon(
                              Icons.emergency,
                              size: 60,
                              color: Colors.white,
                            ),
                            const SizedBox(height: 8),
                            Text(
                              'SOS',
                              style: Theme.of(context)
                                  .textTheme
                                  .headlineLarge
                                  ?.copyWith(
                                    color: Colors.white,
                                    fontWeight: FontWeight.bold,
                                  ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),

                const SizedBox(height: 24),
                Semantics(
                  liveRegion: true,
                  child: Text(
                    _isHolding
                        ? 'Keep holding...'
                        : tapCount > 0 && trigger.isTapSurface(this)
                            ? '$tapCount of 3 taps'
                            : 'Hold or tap SOS three times',
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: _isHolding ? AppColors.sos : Colors.grey,
                          fontWeight:
                              _isHolding ? FontWeight.bold : FontWeight.normal,
                        ),
                  ),
                ),
                TextButton(
                  onPressed: () => ref
                      .read(emergencyProvider.notifier)
                      .startGestureCountdown(SosTriggerSource.button),
                  child: const Text('Start SOS countdown'),
                ),

                const SizedBox(height: 48),

                // Emergency contacts summary
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Icon(Icons.people, color: AppColors.primary),
                            const SizedBox(width: 8),
                            Text(
                              'Emergency Contacts',
                              style: Theme.of(context)
                                  .textTheme
                                  .titleMedium
                                  ?.copyWith(
                                    fontWeight: FontWeight.bold,
                                  ),
                            ),
                            const Spacer(),
                            Text(
                              '${contacts.length}/5',
                              style: const TextStyle(color: Colors.grey),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        if (contacts.isEmpty)
                          const Text(
                            'No emergency contacts added yet',
                            style: TextStyle(color: Colors.grey),
                          )
                        else
                          ...contacts.take(3).map((c) => Padding(
                                padding:
                                    const EdgeInsets.symmetric(vertical: 4),
                                child: Row(
                                  children: [
                                    const Icon(Icons.person,
                                        size: 16, color: Colors.grey),
                                    const SizedBox(width: 8),
                                    Text(c.name),
                                    if (c.isPrimary) ...[
                                      const SizedBox(width: 8),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 6, vertical: 2),
                                        decoration: BoxDecoration(
                                          color: Theme.of(context)
                                              .colorScheme
                                              .primaryContainer,
                                          borderRadius:
                                              BorderRadius.circular(4),
                                        ),
                                        child: Text(
                                          'Primary',
                                          style: TextStyle(
                                              fontSize: 10,
                                              color: Theme.of(context)
                                                  .colorScheme
                                                  .onPrimaryContainer),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              )),
                      ],
                    ),
                  ),
                ),

                const SizedBox(height: 16),

                // What happens section
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'When you trigger SOS:',
                          style:
                              Theme.of(context).textTheme.titleMedium?.copyWith(
                                    fontWeight: FontWeight.bold,
                                  ),
                        ),
                        const SizedBox(height: 12),
                        _buildInfoRow(Icons.location_on,
                            'Nearby responders receive an approximate area.'),
                        _buildInfoRow(
                            Icons.people, 'Nearby Guardians are alerted'),
                        _buildInfoRow(Icons.sms,
                            'Android can send SMS automatically with permission'),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildInfoRow(IconData icon, String text) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Icon(icon, size: 20, color: AppColors.primary),
          const SizedBox(width: 12),
          Expanded(
            child: Text(text, style: Theme.of(context).textTheme.bodyMedium),
          ),
        ],
      ),
    );
  }
}

class _NearbyHelpProgress extends StatefulWidget {
  const _NearbyHelpProgress({
    required super.key,
    required this.owner,
    required this.requestId,
    required this.initiallyMatched,
  });

  final String owner;
  final String requestId;
  final bool initiallyMatched;

  @override
  State<_NearbyHelpProgress> createState() => _NearbyHelpProgressState();
}

class _RecoveredNearbyRequests extends ConsumerStatefulWidget {
  const _RecoveredNearbyRequests({required super.key, required this.owner});

  final String owner;

  @override
  ConsumerState<_RecoveredNearbyRequests> createState() =>
      _RecoveredNearbyRequestsState();
}

class _RecoveredNearbyRequestsState
    extends ConsumerState<_RecoveredNearbyRequests> {
  late final AppLifecycleListener _lifecycle;
  late final Timer _timer;
  Map<String, (int, int?)> _requests = {};
  final _closing = <String>{};
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _refresh);
    _timer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (_requests.isNotEmpty) unawaited(_refresh());
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _restore());
  }

  Future<void> _restore() async {
    final entries = await NearbyHelpRequestCache.restore(widget.owner);
    if (!mounted) return;
    if (_requests.isEmpty && entries.isNotEmpty) {
      setState(() => _requests =
          entries.map((id, expiry) => MapEntry(id, (expiry, null))));
    }
    await _refresh();
  }

  Future<void> _refresh() async {
    if (!mounted ||
        _loading ||
        (ModalRoute.of(context)?.isCurrent == false) ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    _loading = true;
    try {
      final listing = await NearbyHelpService.list(widget.owner);
      if (!mounted) return;
      final now = DateTime.now().millisecondsSinceEpoch;
      final latest = <String, (int, int?)>{};
      for (final item in (listing['requests'] as List).cast<Map>()) {
        final id = item['requestKey'];
        final expiry = item['expiresAt'];
        if (id is String &&
            expiry is int &&
            expiry > now &&
            !_closing.contains(id)) {
          latest[id] = (expiry, item['activeHelperCount'] as int?);
        }
      }
      for (final entry in _requests.entries) {
        // Absence from a listing is not evidence that an in-flight creation
        // or a delayed server write never happened. Keep only the local
        // unconfirmed reminder until explicit closure or local expiry.
        if (!latest.containsKey(entry.key) &&
            !_closing.contains(entry.key) &&
            entry.value.$1 > now) {
          latest[entry.key] = (entry.value.$1, null);
        }
      }
      setState(() => _requests = latest);
    } catch (_) {
      if (mounted) {
        final now = DateTime.now().millisecondsSinceEpoch;
        setState(() {
          _requests.removeWhere((_, request) => request.$1 <= now);
          _requests.updateAll((_, request) => (request.$1, null));
        });
      }
    } finally {
      _loading = false;
    }
  }

  @override
  void dispose() {
    _timer.cancel();
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final closures = ref.watch(nearbyHelpClosuresProvider);
    final now = DateTime.now().millisecondsSinceEpoch;
    return Column(children: [
      for (final MapEntry(key: id, value: (expiry, available))
          in _requests.entries)
        if (expiry > now && !_closing.contains(id) && !closures.contains(id))
          Card(
            child: ListTile(
              title: const Text('Earlier Nearby Help request'),
              subtitle: Text(switch (available) {
                null =>
                  'Current status unconfirmed. You can still queue a closure.',
                0 => 'Waiting for available volunteers.',
                1 => '1 accepted volunteer is available nearby.',
                _ => '$available accepted volunteers are available nearby.',
              }),
              trailing: TextButton(
                onPressed: () async {
                  await closures.enqueue(widget.owner, id);
                  if (mounted) setState(() => _closing.add(id));
                },
                child: const Text('Mark safe'),
              ),
            ),
          ),
    ]);
  }
}

class _NearbyHelpProgressState extends State<_NearbyHelpProgress> {
  late final AppLifecycleListener _lifecycle;
  late final Timer _timer;
  bool _loading = false;
  bool _stale = false;
  bool _ended = false;
  int? _matched;
  int? _available;
  int? _accepted;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _refresh);
    _timer = Timer.periodic(const Duration(seconds: 15), (_) => _refresh());
    WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
  }

  Future<void> _refresh() async {
    if (!mounted ||
        _loading ||
        _ended ||
        (ModalRoute.of(context)?.isCurrent == false) ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    _loading = true;
    try {
      final listing = await NearbyHelpService.list(widget.owner);
      if (!mounted) return;
      final request = (listing['requests'] as List)
          .cast<Map>()
          .where(
            (item) => item['requestKey'] == widget.requestId,
          )
          .firstOrNull;
      setState(() {
        _ended = request == null;
        _stale = false;
        _matched = request?['invitedCount'] as int?;
        _available = request?['activeHelperCount'] as int?;
        _accepted = request?['helperCount'] as int?;
      });
      if (_ended) _timer.cancel();
    } catch (_) {
      if (mounted) setState(() => _stale = true);
    } finally {
      _loading = false;
    }
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final message = switch ((_ended, _stale, _matched, _available, _accepted)) {
      (true, _, _, _, _) => 'This Nearby Help request has ended.',
      (_, true, _, _, _) =>
        'Could not check current helper responses. Guardian will try again.',
      (_, _, _, 1, _) =>
        '1 volunteer accepted and is available nearby. Directions need two available helpers.',
      (_, _, _, final int count, _) when count > 1 =>
        '$count volunteers accepted and are available nearby.',
      (_, _, _, 0, final int accepted) when accepted > 0 =>
        'Volunteers accepted, but none are currently available nearby.',
      (_, _, 0, _, _) =>
        'No helpers have matched yet. Guardian keeps checking for volunteers.',
      (_, _, final int count, _, _) when count > 0 =>
        'Request created. Waiting for volunteers to accept.',
      _ => widget.initiallyMatched
          ? 'Request created. Check for helpers who accept.'
          : 'No helpers matched at first. Guardian keeps checking for volunteers.',
    };
    return Semantics(liveRegion: true, child: Text(message));
  }
}
