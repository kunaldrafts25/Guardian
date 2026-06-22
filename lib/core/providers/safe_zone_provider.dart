/*
 * Guardian 2.0 - Women's Safety App
 * © 2025 All Rights Reserved - Kunal Singh
 *
 * SafeZone Provider - Geofencing and safe zone management
 */

import 'dart:async';
import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart' show Timestamp;
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:geolocator/geolocator.dart';
import 'package:guardian/core/models/user_model.dart'
    show LocationMode, EmergencyContact;
import 'package:guardian/core/providers/contacts_provider.dart';
import 'package:guardian/core/providers/settings_provider.dart';
import 'package:guardian/core/services/notification_service.dart';
import 'package:guardian/core/services/sos_service.dart';
import 'package:guardian/core/providers/auth_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:guardian/core/models/safe_zone_model.dart';
import 'package:guardian/core/utils/logger.dart';

/// Safe zone state
class SafeZoneState {
  final List<SafeZone> zones;
  final bool isLoading;
  final String? errorMessage;
  final SafeZone? currentZone; // Zone user is currently in
  final bool isInSafeZone;
  final bool hasLocationFix;
  final bool monitoringPaused;
  final bool pausedByLocationMode;

  const SafeZoneState({
    this.zones = const [],
    this.isLoading = false,
    this.errorMessage,
    this.currentZone,
    this.isInSafeZone = false,
    this.hasLocationFix = false,
    this.monitoringPaused = false,
    this.pausedByLocationMode = false,
  });

  SafeZoneState copyWith({
    List<SafeZone>? zones,
    bool? isLoading,
    String? errorMessage,
    SafeZone? currentZone,
    bool? isInSafeZone,
    bool? hasLocationFix,
    bool? monitoringPaused,
    bool? pausedByLocationMode,
    bool clearCurrentZone = false,
    bool clearError = false,
  }) {
    return SafeZoneState(
      zones: zones ?? this.zones,
      isLoading: isLoading ?? this.isLoading,
      errorMessage: clearError ? null : errorMessage ?? this.errorMessage,
      currentZone: clearCurrentZone ? null : currentZone ?? this.currentZone,
      isInSafeZone: isInSafeZone ?? this.isInSafeZone,
      hasLocationFix: hasLocationFix ?? this.hasLocationFix,
      monitoringPaused: monitoringPaused ?? this.monitoringPaused,
      pausedByLocationMode: pausedByLocationMode ?? this.pausedByLocationMode,
    );
  }

  int get count => zones.length;
  static const int maxZones = 10;
  bool get canAddMore => zones.length < maxZones;
}

/// Safe zone notifier
typedef SafeZoneExitSender = Future<NotificationResult> Function({
  required String userName,
  required String zoneName,
  required EmergencyContact primaryContact,
});

class SafeZoneNotifier extends StateNotifier<SafeZoneState> {
  SafeZoneNotifier(
    this._ref,
    this._storageKey, {
    Future<LocationPermission> Function()? checkPermission,
    Stream<Position> Function()? positions,
    SafeZoneExitSender sendExit = NotificationService.sendExitSafeZone,
    DateTime Function() now = DateTime.now,
    bool foreground = true,
  })  : _checkPermission = checkPermission ?? Geolocator.checkPermission,
        _positions = positions ?? _watchPositions,
        _sendExit = sendExit,
        _now = now,
        _foreground = foreground,
        super(const SafeZoneState(isLoading: true)) {
    _ref.listen(locationModeProvider, (_, mode) => _locationModeChanged(mode));
    ready = _load();
  }

  final Ref _ref;
  final String _storageKey;
  final Future<LocationPermission> Function() _checkPermission;
  final Stream<Position> Function() _positions;
  final SafeZoneExitSender _sendExit;
  final DateTime Function() _now;
  late final Future<void> ready;
  bool _loaded = false;
  StreamSubscription<Position>? _positionUpdates;
  Timer? _schedule;
  bool _foreground;
  SafeZone? _confirmedZone;
  DateTime? _lastSampleAt;
  static const _maxFixAge = Duration(seconds: 90);
  int _trackingRevision = 0;
  static const _storage = FlutterSecureStorage();
  Future<void> _lastWrite = Future.value();

  static Stream<Position> _watchPositions() => Geolocator.getPositionStream(
          locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: 20,
      ));

  Future<void> _load() async {
    try {
      final saved = await _storage.read(key: _storageKey);
      final zones = saved == null
          ? <SafeZone>[]
          : (jsonDecode(saved) as List).map((entry) {
              final map = Map<String, dynamic>.from(entry as Map);
              final time = map['createdAt'];
              if (time is int)
                map['createdAt'] = Timestamp.fromMillisecondsSinceEpoch(time);
              return SafeZone.fromJson(map, map['id'] as String);
            }).toList();
      if (mounted) {
        _loaded = true;
        state = SafeZoneState(zones: zones);
        unawaited(refreshMonitoring());
      }
    } catch (error) {
      Logger.warning('Could not load safe zones: ${error.runtimeType}');
      if (mounted)
        state =
            const SafeZoneState(errorMessage: 'Could not load saved zones.');
    }
  }

  Future<bool> _changeZones(List<SafeZone>? Function(List<SafeZone>) update) {
    final write = _lastWrite.then((_) async {
      await ready;
      if (!mounted || !_loaded) return false;
      final zones = update(state.zones);
      if (zones == null) return false;
      try {
        final snapshot = jsonEncode(zones
            .map((zone) => {
                  ...zone.toJson(),
                  'id': zone.id,
                  'createdAt': zone.createdAt.millisecondsSinceEpoch,
                })
            .toList());
        await _storage.write(key: _storageKey, value: snapshot);
      } catch (error) {
        Logger.warning('Could not save safe zones: ${error.runtimeType}');
        if (mounted) {
          state = state.copyWith(errorMessage: 'Could not save your zones.');
        }
        return false;
      }
      if (mounted) {
        state = state.copyWith(zones: zones, clearError: true);
        unawaited(refreshMonitoring());
      }
      return true;
    });
    _lastWrite = write.then<void>((_) {});
    return write;
  }

  Future<bool> addZone(SafeZone zone) =>
      _changeZones((zones) => zones.length < SafeZoneState.maxZones &&
              !zones.any((item) => item.id == zone.id)
          ? [...zones, zone]
          : null);

  Future<bool> updateZone(String id, SafeZone zone) =>
      _changeZones((zones) => zones.any((item) => item.id == id)
          ? zones
              .map((item) => item.id == id ? zone.copyWith(id: id) : item)
              .toList()
          : null);

  Future<bool> removeZone(String id) =>
      _changeZones((zones) => zones.any((item) => item.id == id)
          ? zones.where((item) => item.id != id).toList()
          : null);

  Future<bool> setZoneEnabled(String id, bool enabled) =>
      _changeZones((zones) => zones.any((item) => item.id == id)
          ? zones
              .map((item) =>
                  item.id == id ? item.copyWith(isActive: enabled) : item)
              .toList()
          : null);

  void setForeground(bool foreground) {
    _foreground = foreground;
    unawaited(refreshMonitoring());
  }

  bool _isNight() {
    final hour = _now().toLocal().hour;
    return hour >= 22 || hour < 6;
  }

  void _checkSchedule(bool wasNight) {
    // Re-read local time each minute to follow clock and time-zone changes.
    final now = _now();
    final untilNextMinute =
        Duration(milliseconds: 60000 - now.millisecondsSinceEpoch % 60000);
    _schedule = Timer(untilNextMinute, () {
      if (_isNight() != wasNight) {
        unawaited(refreshMonitoring());
      } else {
        _checkSchedule(wasNight);
      }
    });
  }

  void _locationModeChanged(LocationMode mode) {
    final night = _isNight();
    if (_positionUpdates != null &&
        (mode == LocationMode.guardian ||
            (mode == LocationMode.smart && night))) {
      _schedule?.cancel();
      if (mode == LocationMode.smart) _checkSchedule(night);
      return;
    }
    unawaited(refreshMonitoring());
  }

  Future<void> refreshMonitoring({bool requestPermission = false}) async {
    final revision = ++_trackingRevision;
    _schedule?.cancel();
    final previous = _positionUpdates;
    _positionUpdates = null;
    _resetTracking();
    state = state.copyWith(
      clearCurrentZone: true,
      isInSafeZone: false,
      hasLocationFix: false,
      monitoringPaused: false,
      pausedByLocationMode: false,
    );
    try {
      final cancelled = previous?.cancel();
      if (!mounted ||
          revision != _trackingRevision ||
          !_foreground ||
          !state.zones.any((zone) => zone.isActive)) {
        await cancelled;
        return;
      }
      await _ref.read(locationModeProvider.notifier).ready;
      if (!mounted || revision != _trackingRevision || !_foreground) {
        await cancelled;
        return;
      }
      final mode = _ref.read(locationModeProvider);
      final night = _isNight();
      if (mode == LocationMode.smart) _checkSchedule(night);
      if (mode == LocationMode.ghost ||
          (mode == LocationMode.smart && !night)) {
        state = state.copyWith(pausedByLocationMode: true);
        await cancelled;
        return;
      }
      await cancelled;
      if (!mounted || revision != _trackingRevision) return;
      var permission = await _checkPermission();
      if (!mounted || revision != _trackingRevision) return;
      if (permission == LocationPermission.denied && requestPermission) {
        permission = await Geolocator.requestPermission();
      }
      if (!mounted || revision != _trackingRevision) return;
      if (permission != LocationPermission.always &&
          permission != LocationPermission.whileInUse) {
        _trackingUnavailable(revision);
        return;
      }
      _positionUpdates = _positions().listen(
        (position) {
          if (revision == _trackingRevision) _onPosition(position);
        },
        onError: (Object error) => _trackingUnavailable(revision),
        onDone: () => _trackingUnavailable(revision),
      );
    } catch (_) {
      _trackingUnavailable(revision);
    }
  }

  void _trackingUnavailable(int revision) {
    if (!mounted || revision != _trackingRevision) return;
    _trackingRevision++;
    final previous = _positionUpdates;
    _positionUpdates = null;
    unawaited(previous?.cancel());
    _resetTracking();
    state = state.copyWith(
      clearCurrentZone: true,
      isInSafeZone: false,
      hasLocationFix: false,
      monitoringPaused: true,
    );
  }

  void _resetTracking() {
    _confirmedZone = null;
    _lastSampleAt = null;
  }

  double _distance(Position current, SafeZone zone) =>
      Geolocator.distanceBetween(
          current.latitude, current.longitude, zone.latitude, zone.longitude);

  void _onPosition(Position position) {
    final now = DateTime.now();
    final at = position.timestamp;
    if (!mounted ||
        now.difference(at) > _maxFixAge ||
        at.difference(now) > const Duration(seconds: 5) ||
        (_lastSampleAt != null && !at.isAfter(_lastSampleAt!))) return;
    _lastSampleAt = at;
    final accuracy = position.accuracy;
    if (!accuracy.isFinite ||
        accuracy <= 0 ||
        accuracy > 100 ||
        !position.latitude.isFinite ||
        position.latitude.abs() > 90 ||
        !position.longitude.isFinite ||
        position.longitude.abs() > 180) {
      _publishLocation(null, reliable: false);
      return;
    }
    SafeZone? next;
    var couldBeInside = false;
    for (final zone in state.zones.where((zone) => zone.isActive)) {
      final distance = _distance(position, zone);
      if (distance + accuracy <= zone.radius) {
        next ??= zone;
        if (zone.id == _confirmedZone?.id) {
          next = zone;
          break;
        }
        continue;
      }
      final margin = zone.id == _confirmedZone?.id ? 25 : 0;
      if (distance - accuracy <= zone.radius + margin) couldBeInside = true;
    }
    if (next != null) {
      _confirmedZone = next;
      _publishLocation(next);
      return;
    }
    if (couldBeInside) {
      _publishLocation(null, reliable: false);
      return;
    }
    final previous = _confirmedZone;
    _confirmedZone = null;
    _publishLocation(null);
    if (previous == null) return;
    if (previous.autoGuardianMode) {
      unawaited(_ref.read(locationModeProvider.notifier).setLocationMode(
          LocationMode.guardian,
          onlyFrom: LocationMode.smart));
    }
    if (previous.notifyOnExit)
      unawaited(_notifyExit(previous, _trackingRevision));
  }

  void _publishLocation(SafeZone? next, {bool reliable = true}) {
    state = state.copyWith(
        currentZone: next,
        clearCurrentZone: next == null,
        isInSafeZone: next != null,
        hasLocationFix: reliable);
  }

  Future<void> _notifyExit(SafeZone zone, int revision) async {
    if (!SosService.supportsAutomaticSms) return;
    try {
      await _ref.read(contactsProvider.notifier).ready;
      if (!mounted ||
          revision != _trackingRevision ||
          !state.hasLocationFix ||
          state.isInSafeZone) return;
      final contact = _ref.read(contactsProvider).primaryContact;
      if (contact == null) {
        state = state.copyWith(
            errorMessage:
                'Add a primary contact to send safe-zone exit texts.');
        return;
      }
      final user = _ref.read(currentUserProvider);
      final result = await _sendExit(
        userName: user?.displayName ?? user?.phoneNumber ?? 'Guardian User',
        zoneName: zone.name,
        primaryContact: contact,
      );
      if (result.success) return;
    } catch (error) {
      Logger.warning(
          'Safe Zone exit text could not be sent: ${error.runtimeType}');
    }
    if (mounted && revision == _trackingRevision) {
      state = state.copyWith(
          errorMessage: 'The safe-zone exit text could not be confirmed.');
    }
  }

  @override
  void dispose() {
    _schedule?.cancel();
    _positionUpdates?.cancel();
    super.dispose();
  }
}

/// Safe zone provider
final safeZoneProvider =
    StateNotifierProvider<SafeZoneNotifier, SafeZoneState>((ref) {
  final uid = ref.watch(currentUserProvider.select((user) => user?.uid));
  final lifecycle = WidgetsBinding.instance.lifecycleState;
  return SafeZoneNotifier(ref, 'safe_zones_${uid ?? "guest"}',
      foreground: lifecycle == null ||
          lifecycle == AppLifecycleState.resumed ||
          lifecycle == AppLifecycleState.inactive);
});

/// Is user in safe zone provider
final isInSafeZoneProvider = Provider<bool>((ref) {
  return ref.watch(safeZoneProvider).isInSafeZone;
});

/// Current safe zone provider
final currentSafeZoneProvider = Provider<SafeZone?>((ref) {
  return ref.watch(safeZoneProvider).currentZone;
});

/// Safe zone count provider
final safeZoneCountProvider = Provider<int>((ref) {
  return ref.watch(safeZoneProvider).count;
});
