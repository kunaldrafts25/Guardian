/*
 * Guardian — SafetyServiceBridge
 *
 * Dart-side wrapper for the Android SafetyForegroundService method channel.
 * Controls the background service, receives location updates, and provides
 * the always-available last-known location for SOS alerts.
 *
 * Riverpod provider: safetyServiceProvider
 */

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:guardian/core/utils/logger.dart';

// ═══════════════════════════════════════════════════════
// PROVIDER
// ═══════════════════════════════════════════════════════

final safetyServiceProvider = Provider<SafetyServiceBridge>((ref) {
  final bridge = SafetyServiceBridge.instance;
  ref.onDispose(bridge.dispose);
  return bridge;
});

// ═══════════════════════════════════════════════════════
// STATE
// ═══════════════════════════════════════════════════════

class ServiceLocation {
  final double latitude;
  final double longitude;
  final double accuracy;
  final DateTime timestamp;

  const ServiceLocation({
    required this.latitude,
    required this.longitude,
    required this.accuracy,
    required this.timestamp,
  });

  String get googleMapsLink =>
      'https://maps.google.com/?q=$latitude,$longitude';
}

// ═══════════════════════════════════════════════════════
// BRIDGE
// ═══════════════════════════════════════════════════════

class SafetyServiceBridge {
  static const _serviceChannel = MethodChannel('com.guardian/service');
  static const _emergencyChannel = MethodChannel('com.guardian/emergency');

  ServiceLocation? _lastLocation;
  ServiceLocation? get lastLocation => _lastLocation;

  /// Callback fired when service sends a location update
  void Function(ServiceLocation)? onLocationUpdate;

  /// Callback fired when Android detects the screen-state SOS gesture.
  void Function()? onHardwarePanic;

  static final instance = SafetyServiceBridge._();

  SafetyServiceBridge._() {
    _serviceChannel.setMethodCallHandler(_handleNativeCall);
    _emergencyChannel.setMethodCallHandler(_handleEmergencyCall);
  }

  // ─────────────────────────────────────────────────
  // Service Control
  // ─────────────────────────────────────────────────

  /// Start the Android SafetyForegroundService
  Future<bool> startService() async {
    try {
      if (!await _invokeService('startSafetyService')) return false;
      if (await _waitForService(true)) return true;
    } on MissingPluginException {
      Logger.debug('🛡️ SafetyForegroundService not available (iOS/web)');
      return false;
    } catch (e) {
      Logger.error('🛡️ Failed to start SafetyForegroundService', e);
    }
    await stopService();
    return false;
  }

  /// Stop the Android SafetyForegroundService
  Future<bool> stopService() async {
    try {
      return await _invokeService('stopSafetyService') &&
          await _waitForService(false);
    } catch (e) {
      Logger.error('🛡️ Failed to stop service', e);
      return false;
    }
  }

  /// Check if service is running
  Future<bool> isRunning() async {
    try {
      return await _invokeService('isServiceRunning');
    } catch (_) {
      return false;
    }
  }

  Future<bool> _invokeService(String method) async {
    final result = await _serviceChannel
        .invokeMethod<bool>(method)
        .timeout(const Duration(seconds: 2));
    if (result == null)
      throw StateError('Android did not report monitoring status');
    return result;
  }

  Future<bool> _waitForService(bool running) async {
    for (var attempt = 0; attempt < 20; attempt++) {
      if (await _invokeService('isServiceRunning') == running) return true;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    return false;
  }

  // ─────────────────────────────────────────────────
  // Location
  // ─────────────────────────────────────────────────

  /// Get the last location cached by the foreground service
  /// This is always available as long as the service has been running
  Future<ServiceLocation?> getLastServiceLocation() async {
    try {
      final result = await _serviceChannel.invokeMethod<Map>('getLastLocation');
      if (result != null) {
        _lastLocation = ServiceLocation(
          latitude: (result['latitude'] as num).toDouble(),
          longitude: (result['longitude'] as num).toDouble(),
          accuracy: (result['accuracy'] as num).toDouble(),
          timestamp: DateTime.now(),
        );
        return _lastLocation;
      }
      return null;
    } on MissingPluginException {
      return null;
    } catch (e) {
      Logger.error('Failed to get service location', e);
      return null;
    }
  }

  // ─────────────────────────────────────────────────
  // Native → Dart callbacks
  // ─────────────────────────────────────────────────

  Future<void> _handleNativeCall(MethodCall call) async {
    switch (call.method) {
      case 'onLocationUpdate':
        final args = call.arguments as Map;
        _lastLocation = ServiceLocation(
          latitude: (args['latitude'] as num).toDouble(),
          longitude: (args['longitude'] as num).toDouble(),
          accuracy: (args['accuracy'] as num).toDouble(),
          timestamp: DateTime.now(),
        );
        onLocationUpdate?.call(_lastLocation!);
        break;

      default:
        Logger.debug('Unknown native call: ${call.method}');
    }
  }

  Future<void> _handleEmergencyCall(MethodCall call) async {
    switch (call.method) {
      case 'onHardwarePanic':
        onHardwarePanic?.call();
        break;

      default:
        Logger.debug('Unknown emergency channel call: ${call.method}');
    }
  }

  void dispose() {
    _serviceChannel.setMethodCallHandler(null);
  }
}
