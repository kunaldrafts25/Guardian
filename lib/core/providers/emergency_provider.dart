/*
 * Guardian 2.0 - Women's Safety App
 * © 2025 All Rights Reserved - Kunal Singh
 * 
 * Emergency Provider - Riverpod state management for SOS
 */

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:guardian/core/models/emergency_model.dart';
import 'package:guardian/core/providers/auth_provider.dart';
import 'package:guardian/core/providers/contacts_provider.dart';
import 'package:guardian/core/providers/sos_settings_provider.dart';
import 'package:guardian/core/services/sos_service.dart';
import 'package:guardian/core/services/circle_service.dart';
import 'package:guardian/core/services/sos_sound_service.dart';
import 'package:guardian/core/services/nearby_help_pending_actions.dart';
import 'package:guardian/core/utils/location_utils.dart';
import 'package:guardian/core/utils/logger.dart';

/// Emergency state for the SOS system
enum SosState {
  idle, // No emergency
  countdown, // Countdown before trigger
  triggering, // Triggering emergency
  active, // Emergency is active
  responding, // Guardians responding
  resolving, // Resolving emergency
  error, // Error state
}

/// Emergency state holder
class EmergencyState {
  final SosState state;
  final Emergency? activeEmergency;
  final int countdownSeconds;
  final SosTriggerSource? countdownSource;
  final String? errorMessage;
  final List<String> notifiedContacts;
  final Position? currentLocation;
  final SosAlert? sosAlert;

  const EmergencyState({
    this.state = SosState.idle,
    this.activeEmergency,
    this.countdownSeconds = 0,
    this.countdownSource,
    this.errorMessage,
    this.notifiedContacts = const [],
    this.currentLocation,
    this.sosAlert,
  });

  EmergencyState copyWith({
    SosState? state,
    Emergency? activeEmergency,
    int? countdownSeconds,
    bool clearCountdownSource = false,
    String? errorMessage,
    List<String>? notifiedContacts,
    Position? currentLocation,
    SosAlert? sosAlert,
  }) {
    return EmergencyState(
      state: state ?? this.state,
      activeEmergency: activeEmergency ?? this.activeEmergency,
      countdownSeconds: countdownSeconds ?? this.countdownSeconds,
      countdownSource: clearCountdownSource ? null : countdownSource,
      errorMessage: errorMessage,
      notifiedContacts: notifiedContacts ?? this.notifiedContacts,
      currentLocation: currentLocation ?? this.currentLocation,
      sosAlert: sosAlert ?? this.sosAlert,
    );
  }

  bool get isActive => state == SosState.active || state == SosState.responding;

  /// Get location link for sharing
  String? get locationLink => sosAlert?.locationLink;
}

/// Emergency state notifier
class EmergencyNotifier extends StateNotifier<EmergencyState> {
  final Ref _ref;
  final SosService _sosService = SosService.instance;
  String? _account;
  int _accountSession = 0;
  int _dispatchGeneration = 0;
  Timer? _gestureCountdown;
  Object? _holdCountdown;

  EmergencyNotifier(this._ref)
      : _account = _ref.read(firebaseAuthProvider).currentUser?.uid,
        super(const EmergencyState()) {
    _ref.listen(authStateProvider, (_, next) {
      next.whenData((user) {
        if (_account == user?.uid) return;
        _account = user?.uid;
        _accountSession++;
        _gestureCountdown?.cancel();
        _holdCountdown = null;
        _sosService.clearSession();
        state = const EmergencyState();
        final owner = _account;
        if (owner != null) unawaited(CircleService.retrySosClosures(owner));
      });
    });
    final owner = _account;
    if (owner != null) unawaited(CircleService.retrySosClosures(owner));
    // Listen to SOS service updates
    _sosService.addAlertListener(_onAlertUpdate);
    _sosService.addLocationListener(_onLocationUpdate);
  }

  bool _isCurrentAccount(int session) =>
      mounted &&
      session == _accountSession &&
      _account == _ref.read(firebaseAuthProvider).currentUser?.uid;

  @override
  void dispose() {
    _gestureCountdown?.cancel();
    _sosService.removeAlertListener(_onAlertUpdate);
    _sosService.removeLocationListener(_onLocationUpdate);
    super.dispose();
  }

  /// Handle SOS alert updates
  void _onAlertUpdate(SosAlert alert) {
    state = state.copyWith(
      sosAlert: alert,
      currentLocation: alert.currentLocation,
      notifiedContacts: alert.contactStatuses
          .where((c) => c.smsSent)
          .map((c) => c.contact.name)
          .toList(),
    );
  }

  /// Handle location updates
  void _onLocationUpdate(Position position) {
    state = state.copyWith(currentLocation: position);
  }

  Object? startHoldCountdown() {
    if (state.state != SosState.idle && state.state != SosState.error) {
      return null;
    }
    if (!_isCurrentAccount(_accountSession)) return null;
    final settings = _ref.read(sosSettingsProvider);
    final hold = _holdCountdown = Object();
    state = EmergencyState(
      state: SosState.countdown,
      countdownSeconds: settings.countdownSeconds.clamp(3, 15).toInt(),
    );
    return hold;
  }

  bool isHoldCountdown(Object hold) =>
      mounted &&
      identical(_holdCountdown, hold) &&
      state.state == SosState.countdown &&
      state.countdownSource == null;

  void cancelHoldCountdown(Object hold) {
    if (isHoldCountdown(hold)) cancelCountdown();
  }

  void startGestureCountdown(SosTriggerSource source) {
    if (state.state != SosState.idle && state.state != SosState.error) return;
    final session = _accountSession;
    if (!_isCurrentAccount(session)) return;
    final settings = _ref.read(sosSettingsProvider);
    final seconds = settings.countdownSeconds.clamp(3, 15).toInt();
    final clock = Stopwatch()..start();
    state = EmergencyState(
        state: SosState.countdown,
        countdownSource: source,
        countdownSeconds: seconds);
    if (settings.vibrationEnabled) unawaited(HapticFeedback.mediumImpact());
    if (settings.soundEnabled) {
      unawaited(SosSoundService.instance.playCountdownBeep());
    }
    _gestureCountdown = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!_isCurrentAccount(session) || state.countdownSource != source) {
        timer.cancel();
        return;
      }
      final remaining = seconds - clock.elapsed.inSeconds;
      if (remaining <= 0) {
        timer.cancel();
        if (settings.soundEnabled) {
          unawaited(SosSoundService.instance.playSOSActivation());
        }
        unawaited(triggerEmergency(source: source));
      } else {
        state = state.copyWith(countdownSeconds: remaining);
        if (settings.soundEnabled) {
          unawaited(SosSoundService.instance.playCountdownBeep());
        }
      }
    });
  }

  /// Update countdown
  void updateCountdown(int seconds) {
    if (state.state != SosState.countdown) return;
    if (seconds <= 0) {
      triggerEmergency();
    } else {
      state = state.copyWith(countdownSeconds: seconds);
    }
  }

  /// Cancel countdown
  void cancelCountdown() {
    _holdCountdown = null;
    _gestureCountdown?.cancel();
    if (state.state == SosState.countdown) state = const EmergencyState();
  }

  /// Trigger the emergency with real location and SMS
  Future<void> triggerEmergency(
      {SosTriggerSource source = SosTriggerSource.button}) async {
    if (state.state == SosState.triggering ||
        state.state == SosState.resolving ||
        state.isActive) {
      return;
    }
    final session = _accountSession;
    if (!_isCurrentAccount(session)) return;
    final dispatch = ++_dispatchGeneration;
    bool canDispatch() =>
        dispatch == _dispatchGeneration && _isCurrentAccount(session);
    final firebaseUser = _ref.read(firebaseAuthProvider).currentUser;
    _holdCountdown = null;
    _gestureCountdown?.cancel();
    state =
        state.copyWith(state: SosState.triggering, clearCountdownSource: true);

    try {
      // Get emergency contacts from contacts provider
      await _ref.read(contactsProvider.notifier).ready;
      if (!canDispatch()) return;
      final contacts = [..._ref.read(contactsProvider).contacts]..sort(
          (first, second) =>
              (second.isPrimary ? 1 : 0).compareTo(first.isPrimary ? 1 : 0));

      // Get custom message from settings
      final settings = _ref.read(sosSettingsProvider);

      Logger.info('🚨 SOS TRIGGERED via ${source.name}');

      // Get real user identity from Firebase Auth
      final realName =
          firebaseUser?.displayName ?? firebaseUser?.email ?? 'Guardian User';
      final realUid = firebaseUser?.uid;

      // Trigger SOS via the unified service
      final alert = await _sosService.triggerSos(
        contacts: contacts,
        source: source,
        customMessage:
            settings.customMessage.isNotEmpty ? settings.customMessage : null,
        userName: realName,
        userId: realUid,
      );

      if (!canDispatch()) return;
      if (alert == null) {
        throw Exception('Failed to create SOS alert');
      }

      final confirmed = alert.contactStatuses.where((status) => status.smsSent);
      // Create emergency record for UI
      final emergency = Emergency(
        id: alert.id,
        userId: realUid ?? 'anonymous',
        status: EmergencyStatus.active,
        startedAt: alert.startedAt,
        notifiedContacts:
            confirmed.map((status) => status.contact.phone).toList(),
      );

      state = state.copyWith(
        state: SosState.active,
        activeEmergency: emergency,
        sosAlert: alert,
        currentLocation: alert.currentLocation,
        notifiedContacts:
            confirmed.map((status) => status.contact.name).toList(),
      );

      Logger.info(
          '✅ Emergency activated. ${alert.notifiedCount}/${alert.contactStatuses.length} contact SMS sends confirmed.');

      // Auto-call emergency services if enabled
      final dialerSettings = _ref.read(sosSettingsProvider);
      if (dialerSettings.autoCallEmergency && canDispatch()) {
        await _sosService.callEmergencyServices(
            number: dialerSettings.emergencyNumber);
      }
    } catch (e) {
      if (!canDispatch()) return;
      Logger.error('Error triggering emergency', e);
      state = state.copyWith(
        state: SosState.error,
        errorMessage: 'Failed to trigger emergency: $e',
      );
    }
  }

  /// Trigger SOS from shake detection
  Future<void> triggerFromShake() async {
    await triggerEmergency(source: SosTriggerSource.shake);
  }

  /// Trigger SOS from hardware power button 3-tap (covert panic)
  /// NO countdown — fires immediately with CRITICAL risk classification.
  /// Bypasses all verification delays to protect against active assault.
  Future<void> triggerFromHardwarePanic() async {
    await triggerEmergency(source: SosTriggerSource.hardware);
  }

  Future<void> retryNearbyHelp() => _sosService.retryNearbyHelp();

  /// Add a responder
  void addResponder(String responderId) {
    Logger.info('🙋 Responder joined: $responderId');
    state = state.copyWith(state: SosState.responding);
  }

  /// Cancel the emergency (mark as safe)
  Future<void> cancelEmergency({bool? markedSafe}) async {
    if (!state.isActive && state.state != SosState.triggering) return;
    final session = _accountSession;
    if (!_isCurrentAccount(session)) return;
    _dispatchGeneration++;
    if (!_sosService.hasActiveAlert) {
      state = const EmergencyState();
      return;
    }
    final userMarkedSafe = markedSafe ?? state.isActive;
    state = state.copyWith(state: SosState.resolving);

    try {
      Logger.info('🚫 Emergency cancelled by user');

      await _sosService.markAsSafe(
        closeNearby: _ref.read(nearbyHelpClosuresProvider).enqueue,
        markedSafe: userMarkedSafe,
      );

      if (_isCurrentAccount(session)) state = const EmergencyState();
    } catch (e) {
      if (!_isCurrentAccount(session)) return;
      Logger.error('Error cancelling emergency', e);
      state = state.copyWith(
        state: SosState.error,
        errorMessage: 'Failed to cancel emergency: $e',
      );
    }
  }

  /// Resolve the emergency (marked as safe)
  Future<void> resolveEmergency() async {
    await cancelEmergency(markedSafe: true);
  }

  /// Call emergency services
  Future<void> callEmergencyServices() async {
    final settings = _ref.read(sosSettingsProvider);
    await _sosService.callEmergencyServices(number: settings.emergencyNumber);
  }

  Future<bool> refreshLocation() => _sosService.refreshLocation();

  /// Get current location
  Future<Position?> getCurrentLocation() async {
    return await LocationUtils.getCurrentPosition();
  }

  /// Reset error state
  void clearError() {
    state = state.copyWith(state: SosState.idle, errorMessage: null);
  }
}

/// Emergency provider
final emergencyProvider =
    StateNotifierProvider<EmergencyNotifier, EmergencyState>((ref) {
  return EmergencyNotifier(ref);
});

/// Is emergency active
final isEmergencyActiveProvider = Provider<bool>((ref) {
  return ref.watch(emergencyProvider).isActive;
});

/// Current location during emergency
final emergencyLocationProvider = Provider<Position?>((ref) {
  return ref.watch(emergencyProvider).currentLocation;
});

/// Location link for sharing
final emergencyLocationLinkProvider = Provider<String?>((ref) {
  return ref.watch(emergencyProvider).locationLink;
});
