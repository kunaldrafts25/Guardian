/*
 * Guardian 2.0 - Women's Safety App
 * © 2025 All Rights Reserved - Kunal Singh
 * 
 * SOS Service - Unified SOS orchestration service
 * 
 * This service coordinates all emergency functions:
 * - Location tracking
 * - SMS alerts
 * - Push notifications
 * - Emergency state management
 * - Firebase alert storage
 */

import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:guardian/core/services/circle_service.dart';
import 'package:guardian/core/services/nearby_help_service.dart';
import 'package:guardian/core/services/nearby_help_request_cache.dart';
import 'package:uuid/uuid.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:guardian/core/services/guardian_backend.dart';
import 'package:geolocator/geolocator.dart';
import 'package:guardian/core/models/user_model.dart';
import 'package:guardian/core/utils/logger.dart';
import 'package:guardian/core/utils/validation_utils.dart';
import 'package:url_launcher/url_launcher.dart';

// Method channel to native SmsManager (automatic SMS — no user tap)
const MethodChannel _smsChannel = MethodChannel('com.guardian/sms');
const MethodChannel _serviceChannel = MethodChannel('com.guardian/service');
const MethodChannel _emergencyChannel = MethodChannel('com.guardian/emergency');

/// SOS trigger source
enum SosTriggerSource {
  button, // Manual button press
  shake, // Shake detection
  widget, // Home screen widget
  hardware,
  tripleTap,
  loudSound,
  impact,
  scheduled, // Check-in timer expired
}

/// SOS alert status
enum SosAlertStatus {
  pending, // Alert created but not sent
  sending, // Currently sending alerts
  active, // Alerts sent, emergency active
  resolved, // User marked safe
  cancelled, // User cancelled before sending
  failed, // Failed to send alerts
}

/// Individual contact alert status
class ContactAlertStatus {
  final EmergencyContact contact;
  final bool pending;
  final bool smsSent;
  final bool pushSent;
  final DateTime? sentAt;
  final String? error;

  const ContactAlertStatus({
    required this.contact,
    this.pending = false,
    this.smsSent = false,
    this.pushSent = false,
    this.sentAt,
    this.error,
  });

  ContactAlertStatus copyWith({
    bool? smsSent,
    bool? pushSent,
    DateTime? sentAt,
    String? error,
  }) {
    return ContactAlertStatus(
      contact: contact,
      pending: pending,
      smsSent: smsSent ?? this.smsSent,
      pushSent: pushSent ?? this.pushSent,
      sentAt: sentAt ?? this.sentAt,
      error: error ?? this.error,
    );
  }
}

enum CircleSosStatus { sending, open, locationShared, expired, unconfirmed }

enum NearbyHelpStatus {
  unavailable,
  sending,
  retrying,
  rateLimited,
  sent,
  noHelpers,
  failed,
  expired
}

/// Active SOS alert data
class SosAlert {
  final String id;
  final SosTriggerSource source;
  final SosAlertStatus status;
  final DateTime startedAt;
  final DateTime? resolvedAt;
  final Position? initialLocation;
  final Position? currentLocation;
  final List<ContactAlertStatus> contactStatuses;
  final String? customMessage;
  final NearbyHelpStatus nearbyHelp;
  final CircleSosStatus? circleSos;

  const SosAlert({
    required this.id,
    required this.source,
    required this.status,
    required this.startedAt,
    this.resolvedAt,
    this.initialLocation,
    this.currentLocation,
    this.contactStatuses = const [],
    this.customMessage,
    this.nearbyHelp = NearbyHelpStatus.unavailable,
    this.circleSos,
  });

  SosAlert copyWith({
    SosAlertStatus? status,
    DateTime? resolvedAt,
    Position? initialLocation,
    Position? currentLocation,
    List<ContactAlertStatus>? contactStatuses,
    NearbyHelpStatus? nearbyHelp,
    CircleSosStatus? circleSos,
  }) {
    return SosAlert(
      id: id,
      source: source,
      status: status ?? this.status,
      startedAt: startedAt,
      resolvedAt: resolvedAt ?? this.resolvedAt,
      initialLocation: initialLocation ?? this.initialLocation,
      currentLocation: currentLocation ?? this.currentLocation,
      contactStatuses: contactStatuses ?? this.contactStatuses,
      customMessage: customMessage,
      nearbyHelp: nearbyHelp ?? this.nearbyHelp,
      circleSos: circleSos ?? this.circleSos,
    );
  }

  /// Get Google Maps link for current location
  String get locationLink {
    final location = currentLocation ?? initialLocation;
    if (location == null ||
        !location.latitude.isFinite ||
        !location.longitude.isFinite ||
        location.latitude.abs() > 90 ||
        location.longitude.abs() > 180) {
      return '';
    }
    return 'https://maps.google.com/?q=${location.latitude},${location.longitude}';
  }

  /// Count of successfully notified contacts
  int get notifiedCount =>
      contactStatuses.where((c) => c.smsSent || c.pushSent).length;
}

/// Callback types
typedef SosAlertCallback = void Function(SosAlert alert);
typedef LocationUpdateCallback = void Function(Position position);

/// SOS Service - Main orchestrator for emergency alerts
class SosService {
  static SosService? _instance;
  static SosService get instance => _instance ??= SosService._();

  SosService._();

  // Current active alert
  SosAlert? _activeAlert;
  int _triggerGeneration = 0;
  String? _activeUserId;
  String _activeUserName = 'Guardian';
  bool _nearbyAttempted = false;
  Timer? _nearbyRetryTimer;
  Future<List<ContactAlertStatus>>? _pendingContactSends;
  Future<bool>? _circleSosDispatch;
  Timer? _circleExpiryTimer;
  bool _sharingCircleFix = false;
  DateTime? _nearbyDispatchStartedAt;
  SosAlert? get activeAlert => _activeAlert;
  static bool get supportsAutomaticSms =>
      const bool.fromEnvironment('GUARDIAN_ANDROID_AUTOMATIC_SMS') &&
      !kIsWeb &&
      defaultTargetPlatform == TargetPlatform.android;

  bool get hasActiveAlert =>
      _activeAlert != null &&
      (_activeAlert!.status == SosAlertStatus.active ||
          _activeAlert!.status == SosAlertStatus.sending);

  // Location tracking
  StreamSubscription<Position>? _locationSubscription;

  // Callbacks
  final List<SosAlertCallback> _alertListeners = [];
  final List<LocationUpdateCallback> _locationListeners = [];

  /// Register alert listener
  void addAlertListener(SosAlertCallback callback) {
    _alertListeners.add(callback);
  }

  /// Remove alert listener
  void removeAlertListener(SosAlertCallback callback) {
    _alertListeners.remove(callback);
  }

  /// Register location listener
  void addLocationListener(LocationUpdateCallback callback) {
    _locationListeners.add(callback);
  }

  /// Remove location listener
  void removeLocationListener(LocationUpdateCallback callback) {
    _locationListeners.remove(callback);
  }

  /// Notify all alert listeners
  void _notifyAlertListeners() {
    if (_activeAlert != null) {
      for (final callback in _alertListeners) {
        callback(_activeAlert!);
      }
    }
  }

  /// Trigger SOS alert
  ///
  /// [contacts] - List of emergency contacts to notify
  /// [source] - What triggered the SOS
  /// [customMessage] - Optional custom message
  /// [userName] - Display name for SMS message
  /// [userId] - Firebase Auth UID for Firestore storage
  Future<SosAlert?> triggerSos({
    required List<EmergencyContact> contacts,
    required SosTriggerSource source,
    String? customMessage,
    String? userName,
    String? userId,
  }) async {
    if (_activeAlert != null) {
      Logger.warning('SOS already active, ignoring trigger');
      return hasActiveAlert && _activeUserId == userId ? _activeAlert : null;
    }

    final generation = ++_triggerGeneration;
    Logger.info('🚨 SOS TRIGGERED via ${source.name}');
    final recipients = EmergencyContact.distinctSmsRecipients(contacts);
    final automaticSms = supportsAutomaticSms;
    final contactStatuses = recipients.map((contact) {
      final valid =
          ValidationUtils.normalizeSmsRecipient(contact.phone) != null;
      return ContactAlertStatus(
        contact: contact,
        pending: automaticSms && valid,
        error: valid ? null : 'Update this contact with a single phone number.',
      );
    }).toList();
    final startedAt = DateTime.now();
    final alertId = const Uuid().v4();
    bool isCurrent() =>
        generation == _triggerGeneration &&
        _activeAlert?.id == alertId &&
        hasActiveAlert &&
        (userId == null || FirebaseAuth.instance.currentUser?.uid == userId);

    _activeUserId = userId;
    _activeUserName = userName ?? 'Guardian';
    _nearbyRetryTimer?.cancel();
    _nearbyAttempted = false;
    _nearbyDispatchStartedAt = startedAt;
    _activeAlert = SosAlert(
      id: alertId,
      source: source,
      status: SosAlertStatus.sending,
      startedAt: startedAt,
      customMessage: customMessage,
      contactStatuses: contactStatuses,
      nearbyHelp: userId == null || GuardianBackend.directDownload
          ? NearbyHelpStatus.unavailable
          : NearbyHelpStatus.sending,
    );
    _notifyAlertListeners();
    if (!isCurrent()) return null;
    if (userId != null && GuardianBackend.directDownload) {
      _circleSosDispatch = _openCircleSos(userId, alertId, isCurrent);
    }

    Position? position;
    Position? freshPosition;
    Object? locationError;
    try {
      freshPosition = await NearbyHelpService.currentPosition(
        requestPermission: source == SosTriggerSource.button ||
            source == SosTriggerSource.tripleTap,
      ).timeout(const Duration(seconds: 12));
      position = freshPosition;
    } catch (error) {
      if (!isCurrent()) return null;
      locationError = error;
      Logger.warning('SOS location unavailable: ${error.runtimeType}');
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
        try {
          final cached = await _serviceChannel
              .invokeMethod<Map>('getLastLocation')
              .timeout(const Duration(seconds: 2));
          if (cached != null) {
            final stamp = (cached['timestamp'] as num?)?.toInt() ?? 0;
            if (stamp >
                DateTime.now()
                    .subtract(const Duration(minutes: 15))
                    .millisecondsSinceEpoch) {
              position = Position(
                latitude: (cached['latitude'] as num).toDouble(),
                longitude: (cached['longitude'] as num).toDouble(),
                accuracy: (cached['accuracy'] as num).toDouble(),
                altitude: 0,
                heading: 0,
                speed: 0,
                speedAccuracy: 0,
                altitudeAccuracy: 0,
                headingAccuracy: 0,
                timestamp: DateTime.fromMillisecondsSinceEpoch(stamp),
              );
            }
          }
        } catch (e) {
          Logger.warning('No cached SOS location: ${e.runtimeType}');
        }
      }
    }

    if (!isCurrent()) {
      return null;
    }
    if (position != null &&
        !_updateLocation(alertId, position, initial: true)) {
      position = null;
      freshPosition = null;
      locationError = const FormatException('Invalid SOS location fix');
    }
    if (!isCurrent()) return null;

    if (userId != null && !GuardianBackend.directDownload) {
      if (freshPosition != null) {
        unawaited(_requestNearbyHelp(_activeAlert!, freshPosition));
      } else {
        _handleNearbyFailure(_activeAlert!,
            locationError ?? StateError('No SOS location available'));
      }
    }

    if (!isCurrent()) return null;
    final sends = Future.wait([
      for (final (index, status) in contactStatuses.indexed)
        if (status.pending)
          () async {
            final result = await _sendAlertToContact(
              contact: status.contact,
              position: position,
              userName: userName ?? 'Guardian',
              customMessage: customMessage,
            );
            if (isCurrent()) {
              final statuses = [..._activeAlert!.contactStatuses];
              statuses[index] = result;
              _activeAlert = _activeAlert!.copyWith(contactStatuses: statuses);
              _notifyAlertListeners();
            }
            return result;
          }(),
    ]);
    _pendingContactSends = sends;
    await sends;
    if (!isCurrent()) {
      return null;
    }
    _pendingContactSends = null;

    // Update alert with results
    _activeAlert = _activeAlert!.copyWith(
      status: SosAlertStatus.active,
    );

    _notifyAlertListeners();

    // Save alert to Firebase (with real userId)
    if (userId != null) {
      unawaited(saveAlertToFirebase(_activeAlert!, userId: userId));
    }

    // Start location tracking
    _startLocationTracking();

    Logger.info(
        '✅ SOS Alert active. ${_activeAlert!.notifiedCount}/${recipients.length} contact sends confirmed');

    return _activeAlert;
  }

  Future<bool> _openCircleSos(
      String owner, String id, bool Function() isCurrent) async {
    var attempted = false;
    try {
      final pair = await CircleService.sosContact(owner);
      if (pair == null || !isCurrent()) return false;
      attempted = true;
      _setCircleSos(id, CircleSosStatus.sending);
      final response = await CircleService.call(owner, 'create', {
        'id': id,
        'kind': 'sos',
        'minutes': 15,
        'quiet': 'any',
        'primary': pair,
        'startedAt': _activeAlert?.startedAt.millisecondsSinceEpoch,
      }, isCurrent);
      if (!isCurrent()) return attempted;
      if (response['state'] != 'open' || response['kind'] != 'sos') {
        _setCircleSos(id, CircleSosStatus.unconfirmed);
        return attempted;
      }
      final expiresAt = response['expiresAt'];
      if (expiresAt is! int) {
        _setCircleSos(id, CircleSosStatus.unconfirmed);
        return attempted;
      }
      final remaining = Duration(
        milliseconds: expiresAt - DateTime.now().millisecondsSinceEpoch,
      );
      if (remaining <= Duration.zero) {
        _setCircleSos(id, CircleSosStatus.expired);
        return attempted;
      }
      _circleExpiryTimer = Timer(
        remaining,
        () => _setCircleSos(id, CircleSosStatus.expired),
      );
      _setCircleSos(id, CircleSosStatus.open);
      final position = _activeAlert?.currentLocation;
      if (position != null) _shareCircleFix(id, position);
    } catch (_) {
      if (isCurrent()) _setCircleSos(id, CircleSosStatus.unconfirmed);
    }
    return attempted;
  }

  void _setCircleSos(String id, CircleSosStatus status) {
    final alert = _activeAlert;
    if (alert == null || alert.id != id || !_ownsActiveAlert(alert)) return;
    _activeAlert = alert.copyWith(circleSos: status);
    _notifyAlertListeners();
  }

  void _shareCircleFix(String id, Position position) {
    final owner = _activeUserId;
    final alert = _activeAlert;
    final age = DateTime.now().difference(position.timestamp);
    if (owner == null ||
        alert == null ||
        alert.id != id ||
        !_ownsActiveAlert(alert) ||
        alert.circleSos != CircleSosStatus.open ||
        _sharingCircleFix ||
        position.accuracy <= 0 ||
        position.accuracy > 200 ||
        age > const Duration(minutes: 2) ||
        age < const Duration(seconds: -10)) {
      return;
    }
    _sharingCircleFix = true;
    unawaited(() async {
      try {
        final response = await CircleService.call(owner, 'attachSosFix', {
          'id': id,
          'privateFix': {
            'latitude': position.latitude,
            'longitude': position.longitude,
            'accuracy': position.accuracy,
            'time': position.timestamp.millisecondsSinceEpoch,
          },
        });
        if (response['shared'] == true &&
            _activeAlert?.circleSos == CircleSosStatus.open) {
          _setCircleSos(id, CircleSosStatus.locationShared);
        }
      } catch (_) {
        // The next fresh fix or a manual location refresh can retry.
      } finally {
        if (_activeAlert?.id == id) _sharingCircleFix = false;
      }
    }());
  }

  void _setNearbyStatus(String id, NearbyHelpStatus status) {
    final alert = _activeAlert;
    if (alert == null || alert.id != id || !hasActiveAlert) return;
    _activeAlert = alert.copyWith(nearbyHelp: status);
    _notifyAlertListeners();
  }

  bool _ownsActiveAlert(SosAlert alert) =>
      hasActiveAlert &&
      _activeAlert?.id == alert.id &&
      _activeUserId != null &&
      FirebaseAuth.instance.currentUser?.uid == _activeUserId;

  Duration _timeToRetry(SosAlert alert) =>
      (_nearbyDispatchStartedAt ?? alert.startedAt)
          .add(NearbyHelpService.retryWindow)
          .difference(DateTime.now());

  Future<void> retryNearbyHelp({bool automatic = false}) async {
    final alert = _activeAlert;
    if (alert == null) return;
    final status = alert.nearbyHelp;
    if (status != NearbyHelpStatus.retrying &&
        status != NearbyHelpStatus.rateLimited &&
        (automatic ||
            (status != NearbyHelpStatus.failed &&
                status != NearbyHelpStatus.expired))) {
      return;
    }
    _nearbyRetryTimer?.cancel();
    if (!_ownsActiveAlert(alert)) {
      _setNearbyStatus(alert.id, NearbyHelpStatus.failed);
      return;
    }
    if (_timeToRetry(alert) <= Duration.zero) {
      if (automatic) {
        _setNearbyStatus(alert.id, NearbyHelpStatus.expired);
        return;
      }
      // An explicit retry may start a fresh dispatch window for this SOS.
      // Reusing the ID preserves any prior acknowledgement or closure on the server.
      _nearbyDispatchStartedAt = DateTime.now();
    }

    _setNearbyStatus(alert.id, NearbyHelpStatus.sending);
    try {
      // Retries get a new fix. The user may have moved while the network was down.
      final position = await NearbyHelpService.currentPosition(
        requestPermission: !automatic,
      );
      _updateLocation(alert.id, position);
      await _requestNearbyHelp(alert, position);
    } catch (error) {
      _handleNearbyFailure(alert, error);
    }
  }

  Future<void> _requestNearbyHelp(SosAlert alert, Position position) async {
    if (!_ownsActiveAlert(alert)) {
      _setNearbyStatus(alert.id, NearbyHelpStatus.failed);
      return;
    }
    if (_timeToRetry(alert) <= Duration.zero) {
      _setNearbyStatus(alert.id, NearbyHelpStatus.expired);
      return;
    }
    _nearbyAttempted = true;
    _setNearbyStatus(alert.id, NearbyHelpStatus.sending);
    if (!_ownsActiveAlert(alert)) return;
    try {
      final owner = _activeUserId!;
      // Keep the opaque request identity before transport. If the server
      // accepted the request but its response was lost, restart recovery can
      // still expose a clearly unconfirmed request and queue explicit closure.
      final estimatedExpiry = (_nearbyDispatchStartedAt ?? alert.startedAt)
          .add(const Duration(minutes: 15))
          .millisecondsSinceEpoch;
      try {
        await NearbyHelpRequestCache.remember(owner, alert.id, estimatedExpiry)
            .timeout(const Duration(seconds: 1));
      } catch (_) {
        // Do not prevent the emergency attempt if local storage is unavailable.
      }
      if (!_ownsActiveAlert(alert)) return;
      final result = await NearbyHelpService.request(
        alert.id,
        position,
        expectedOwner: owner,
        startedAt: _nearbyDispatchStartedAt ?? alert.startedAt,
      );
      if (!_ownsActiveAlert(alert)) return;
      final expiresAt = result['expiresAt'];
      if (expiresAt is int) {
        unawaited(NearbyHelpRequestCache.remember(owner, alert.id, expiresAt));
      }
      _setNearbyStatus(
        alert.id,
        result['invitedCount'] == 0
            ? NearbyHelpStatus.noHelpers
            : NearbyHelpStatus.sent,
      );
    } catch (error) {
      _handleNearbyFailure(alert, error);
    }
  }

  void _handleNearbyFailure(SosAlert alert, Object error) {
    if (!_ownsActiveAlert(alert)) return;
    Logger.warning('Nearby SOS request failed: ${error.runtimeType}');
    if (!NearbyHelpService.isRetryable(error)) {
      _setNearbyStatus(alert.id, NearbyHelpStatus.failed);
      return;
    }
    final remaining = _timeToRetry(alert);
    if (remaining <= Duration.zero) {
      _setNearbyStatus(alert.id, NearbyHelpStatus.expired);
      return;
    }
    _setNearbyStatus(
        alert.id,
        NearbyHelpService.isRequestRateLimit(error)
            ? NearbyHelpStatus.rateLimited
            : NearbyHelpStatus.retrying);
    const interval = Duration(seconds: 15);
    _nearbyRetryTimer?.cancel();
    _nearbyRetryTimer = Timer(remaining < interval ? remaining : interval, () {
      unawaited(retryNearbyHelp(automatic: true));
    });
  }

  /// Send alert to a single contact
  Future<ContactAlertStatus> _sendAlertToContact({
    required EmergencyContact contact,
    required Position? position,
    required String userName,
    String? customMessage,
  }) async {
    bool smsSent = false;
    String? error;

    try {
      // Build SMS message
      final message = _buildSosMessage(
        userName: userName,
        position: position,
        customMessage: customMessage,
      );

      final result = await sendContactMessage(contact.phone, message);
      smsSent = result == true;
      if (!smsSent) {
        error = result == null
            ? 'SMS unconfirmed. Check Messages before resending.'
            : 'Automatic SMS was not sent.';
      }
    } catch (e) {
      Logger.warning('SMS submission failed: ${e.runtimeType}');
      error = 'Automatic SMS was not sent.';
    }

    return ContactAlertStatus(
      contact: contact,
      smsSent: smsSent,
      pushSent: false, // FCM requires backend
      sentAt: smsSent ? DateTime.now() : null,
      error: error,
    );
  }

  /// Build SOS message with location
  String _buildSosMessage({
    required String userName,
    required Position? position,
    String? customMessage,
  }) {
    final buffer = StringBuffer();

    buffer.writeln('🚨 EMERGENCY ALERT 🚨');
    buffer.writeln('$userName needs help!');

    if (customMessage != null && customMessage.isNotEmpty) {
      buffer.writeln(customMessage);
    }

    if (position != null) {
      buffer.writeln();
      final cached =
          DateTime.now().difference(position.timestamp).inMinutes >= 2;
      buffer.writeln(cached
          ? 'Last known location (${position.timestamp.toLocal()}):'
          : 'Location:');
      buffer.writeln(
          'https://maps.google.com/?q=${position.latitude},${position.longitude}');
    } else {
      buffer.writeln();
      buffer.writeln('📍 Location unavailable');
    }

    buffer.writeln();
    buffer.writeln('Sent via Guardian Safety App');

    return buffer.toString();
  }

  /// On Android, await the platform's send result. Null means timeout or partial send.
  Future<bool?> sendContactMessage(String phone, String message) async {
    if (!supportsAutomaticSms) return false;
    final recipient = ValidationUtils.normalizeSmsRecipient(phone);
    if (recipient == null || message.trim().isEmpty) return false;
    try {
      return await _smsChannel.invokeMethod<bool>('sendEmergencySms', {
        'phone': recipient,
        'message': message,
      }).timeout(const Duration(seconds: 14));
    } on TimeoutException {
      return null;
    } catch (error) {
      Logger.warning('SMS could not be sent: ${error.runtimeType}');
      return false;
    }
  }

  String? emergencyMessage() {
    final alert = _activeAlert;
    if (alert == null || !hasActiveAlert) return null;
    return _buildSosMessage(
      userName: _activeUserName,
      position: alert.currentLocation,
      customMessage: alert.customMessage,
    );
  }

  Future<bool> openEmergencyMessage(EmergencyContact contact) async {
    final message = emergencyMessage();
    final number = ValidationUtils.normalizeSmsRecipient(contact.phone);
    if (message == null || number == null || kIsWeb) return false;
    try {
      if (defaultTargetPlatform == TargetPlatform.iOS) {
        final opened = await _smsChannel.invokeMethod<bool>(
          'composeEmergencySms',
          {'phone': number, 'message': message},
        ).timeout(const Duration(seconds: 3));
        return opened == true;
      }
      if (defaultTargetPlatform == TargetPlatform.android) {
        return await launchUrl(contactSmsUri(number, message)!);
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  static Uri? contactSmsUri(String phone, String message) {
    final recipient = ValidationUtils.normalizeSmsRecipient(phone);
    return recipient == null
        ? null
        : Uri(
            scheme: 'sms',
            path: recipient,
            query: 'body=${Uri.encodeComponent(message)}');
  }

  /// Start continuous location tracking during emergency
  void _startLocationTracking() {
    _locationSubscription?.cancel();

    if (kIsWeb) {
      Logger.info('📍 Location tracking not available on web');
      return;
    }

    final id = _activeAlert?.id;
    if (id == null ||
        (defaultTargetPlatform != TargetPlatform.android &&
            defaultTargetPlatform != TargetPlatform.iOS)) {
      return;
    }
    _locationSubscription = Geolocator.getPositionStream(
      locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: 10, // Update every 10 meters
      ),
    ).listen(
      (position) {
        if (_updateLocation(id, position)) {
          for (final callback in _locationListeners) {
            callback(position);
          }

          Logger.debug(
              '📍 Location updated (accuracy: ${position.accuracy.toStringAsFixed(0)}m)');
        }
      },
      onError: (error) {
        Logger.warning('Location stream error: ${error.runtimeType}');
      },
    );

    Logger.info('📍 Location tracking started');
  }

  bool _updateLocation(String id, Position position, {bool initial = false}) {
    final alert = _activeAlert;
    if (alert == null ||
        alert.id != id ||
        !hasActiveAlert ||
        !position.latitude.isFinite ||
        !position.longitude.isFinite ||
        position.latitude.abs() > 90 ||
        position.longitude.abs() > 180 ||
        !position.accuracy.isFinite ||
        position.accuracy < 0 ||
        position.timestamp
            .isBefore(alert.currentLocation?.timestamp ?? position.timestamp)) {
      return false;
    }
    _activeAlert = alert.copyWith(
      initialLocation: initial ? position : null,
      currentLocation: position,
    );
    _notifyAlertListeners();
    _shareCircleFix(id, position);
    return true;
  }

  /// Stop location tracking
  void _stopLocationTracking() {
    _locationSubscription?.cancel();
    _locationSubscription = null;
    Logger.info('📍 Location tracking stopped');
  }

  /// Mark as safe - resolve active emergency
  Future<void> markAsSafe({
    required Future<void> Function(String owner, String id) closeNearby,
    String? userName,
    bool markedSafe = true,
  }) async {
    final alert = _activeAlert;
    if (alert == null || !hasActiveAlert) return;

    final pending = _pendingContactSends;
    final circleDispatch = _circleSosDispatch;
    final attemptedNearby = _nearbyAttempted;
    final owner = _activeUserId;
    final name = userName ?? _activeUserName;
    final stoppedBeforeDispatch = alert.status == SosAlertStatus.sending &&
        pending == null &&
        !attemptedNearby &&
        alert.circleSos == null;
    final userMarkedSafe = markedSafe && !stoppedBeforeDispatch;
    final circleClosureAction = userMarkedSafe ? 'safe' : 'cancel';
    Logger.info(userMarkedSafe ? 'User marked as safe' : 'User cancelled SOS');
    _nearbyRetryTimer?.cancel();
    _circleExpiryTimer?.cancel();
    _circleExpiryTimer = null;
    final stopped = alert.copyWith(
      status: userMarkedSafe
          ? SosAlertStatus.resolved
          : SosAlertStatus.cancelled,
      resolvedAt: DateTime.now(),
    );
    _activeAlert = stopped;
    _notifyAlertListeners();
    _stopLocationTracking();

    if (owner != null && circleDispatch != null) {
      // Remember explicit user closure before waiting for in-flight create.
      // The server may have accepted it even if its response was lost.
      await CircleService.recordSosClosure(owner, alert.id,
          startedAt: alert.startedAt.millisecondsSinceEpoch,
          action: circleClosureAction);
      unawaited(circleDispatch.then((attempted) async {
        if (attempted) {
          await CircleService.closeSos(owner, alert.id,
              startedAt: alert.startedAt.millisecondsSinceEpoch,
              action: circleClosureAction);
        }
      }));
    }
    if (attemptedNearby && owner != null) {
      await closeNearby(owner, alert.id);
    }
    final results = pending != null ? await pending : alert.contactStatuses;
    if (_activeAlert?.id != alert.id) return;
    _activeAlert = null;
    _circleSosDispatch = null;
    _sharingCircleFix = false;
    _pendingContactSends = null;

    if (stoppedBeforeDispatch) return;
    if (owner != null && FirebaseAuth.instance.currentUser?.uid == owner) {
      if (alert.status == SosAlertStatus.sending) {
        unawaited(saveAlertToFirebase(
            stopped.copyWith(contactStatuses: results),
            userId: owner));
      } else {
        unawaited(
            updateAlertStatusInFirebase(alert.id, stopped.status));
      }
    }

    if (!userMarkedSafe) return;
    unawaited(Future.wait([
      for (final status in results.where((status) => status.smsSent))
        _sendSafetyConfirmation(
          contact: status.contact,
          userName: name,
          startedAt: alert.startedAt,
        ),
    ]));
  }

  /// Send safety confirmation SMS
  Future<void> _sendSafetyConfirmation({
    required EmergencyContact contact,
    required String userName,
    required DateTime startedAt,
  }) async {
    final utc = startedAt.toUtc().toIso8601String();
    final message = '$userName marked the Guardian SOS that began at '
        '${utc.substring(0, 16).replaceFirst("T", " ")} UTC as safe.';

    try {
      await sendContactMessage(contact.phone, message);
    } catch (e) {
      Logger.warning('Safety SMS submission failed: ${e.runtimeType}');
    }
  }

  Future<bool> refreshLocation() async {
    final id = _activeAlert?.id;
    if (id == null || !hasActiveAlert) return false;
    try {
      final position = await NearbyHelpService.currentPosition()
          .timeout(const Duration(seconds: 12));
      return _updateLocation(id, position);
    } catch (error) {
      Logger.warning('Could not refresh SOS location: ${error.runtimeType}');
      return false;
    }
  }

  /// Open the system dialer with the number filled in.
  static Future<bool> openAndroidSosSettings() async {
    try {
      return await _emergencyChannel.invokeMethod<bool>('openSafetySettings') ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  Future<bool> callEmergencyServices({required String number}) async {
    final target = ValidationUtils.normalizeEmergencyNumber(number);
    if (target == null) return false;
    try {
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
        return await _emergencyChannel
                .invokeMethod<bool>('openDialer', {'number': target}) ??
            false;
      }
      return await launchUrl(Uri(scheme: 'tel', path: target),
          webOnlyWindowName: '_self');
    } on Exception catch (error) {
      Logger.warning('Could not open the phone dialer: ${error.runtimeType}');
      return false;
    }
  }

  // ============ FIREBASE STORAGE ============

  /// Firestore collection reference
  CollectionReference get _alertsCollection =>
      FirebaseFirestore.instance.collection('sos_alerts');

  /// Save alert to Firebase Firestore
  Future<void> saveAlertToFirebase(SosAlert alert, {String? userId}) async {
    try {
      final alertData = {
        'id': alert.id,
        'userId':
            userId ?? 'unknown', // Callers must pass real Firebase Auth UID
        'source': alert.source.name,
        'status': alert.status.name,
        'startedAt': Timestamp.fromDate(alert.startedAt),
        'resolvedAt': alert.resolvedAt != null
            ? Timestamp.fromDate(alert.resolvedAt!)
            : null,
        'initialLocation': alert.initialLocation != null
            ? GeoPoint(
                alert.initialLocation!.latitude,
                alert.initialLocation!.longitude,
              )
            : null,
        'currentLocation': alert.currentLocation != null
            ? GeoPoint(
                alert.currentLocation!.latitude,
                alert.currentLocation!.longitude,
              )
            : null,
        'customMessage': alert.customMessage,
        'notifiedContacts': alert.contactStatuses
            .where((c) => c.smsSent)
            .map((c) => {
                  'name': c.contact.name,
                  'phone': c.contact.phone,
                  'sentAt':
                      c.sentAt != null ? Timestamp.fromDate(c.sentAt!) : null,
                })
            .toList(),
        'createdAt': FieldValue.serverTimestamp(),
      };

      await _alertsCollection.doc(alert.id).set(alertData);
      Logger.info('SOS history saved to Firebase.');
    } catch (e) {
      Logger.warning('SOS history save failed: ${e.runtimeType}');
    }
  }

  /// Update alert status in Firebase
  Future<void> updateAlertStatusInFirebase(
      String alertId, SosAlertStatus status) async {
    try {
      await _alertsCollection.doc(alertId).update({
        'status': status.name,
        'updatedAt': FieldValue.serverTimestamp(),
        if (status == SosAlertStatus.resolved || status == SosAlertStatus.cancelled)
          'resolvedAt': FieldValue.serverTimestamp(),
      });
      Logger.info('☁️ Alert status updated in Firebase: $status');
    } catch (e) {
      Logger.warning('SOS history update failed: ${e.runtimeType}');
    }
  }

  /// Get user's alert history from Firebase
  Future<List<Map<String, dynamic>>> getAlertHistory(String userId,
      {int limit = 10}) async {
    try {
      final snapshot = await _alertsCollection
          .where('userId', isEqualTo: userId)
          .orderBy('startedAt', descending: true)
          .limit(limit)
          .get();

      return snapshot.docs
          .map((doc) => doc.data() as Map<String, dynamic>)
          .toList();
    } catch (e) {
      Logger.warning('SOS history read failed: ${e.runtimeType}');
      return [];
    }
  }

  /// Drop local SOS state when authentication changes.
  void clearSession() {
    _triggerGeneration++;
    _nearbyRetryTimer?.cancel();
    _nearbyRetryTimer = null;
    _circleExpiryTimer?.cancel();
    _circleExpiryTimer = null;
    _stopLocationTracking();
    _activeAlert = null;
    _pendingContactSends = null;
    _circleSosDispatch = null;
    _sharingCircleFix = false;
    _activeUserId = null;
    _activeUserName = 'Guardian';
    _nearbyAttempted = false;
    _nearbyDispatchStartedAt = null;
  }

  /// Dispose resources
  void dispose() {
    clearSession();
    _alertListeners.clear();
    _locationListeners.clear();
    _instance = null;
  }
}
