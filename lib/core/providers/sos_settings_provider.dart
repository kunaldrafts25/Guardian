/*
 * Guardian 2.0 - Women's Safety App
 * © 2025 All Rights Reserved - Kunal Singh
 * 
 * SOS Settings Provider - Configuration for SOS features
 */

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:guardian/core/services/safety_service_bridge.dart';
import 'package:guardian/core/services/guardian_backend.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:guardian/core/utils/logger.dart';
import 'package:guardian/core/utils/validation_utils.dart';

/// SOS Settings state
class SosSettings {
  final bool shakeToSosEnabled;
  final bool hardwareSosEnabled;
  final int countdownSeconds;
  final bool soundEnabled;
  final bool vibrationEnabled;
  final String customMessage;
  final bool autoCallEmergency;
  final String emergencyNumber;

  const SosSettings({
    this.shakeToSosEnabled = false,
    this.hardwareSosEnabled = false,
    this.countdownSeconds = 3,
    this.soundEnabled = true,
    this.vibrationEnabled = true,
    this.customMessage = '',
    this.autoCallEmergency = false,
    this.emergencyNumber = '',
  });

  SosSettings copyWith({
    bool? shakeToSosEnabled,
    bool? hardwareSosEnabled,
    int? countdownSeconds,
    bool? soundEnabled,
    bool? vibrationEnabled,
    String? customMessage,
    bool? autoCallEmergency,
    String? emergencyNumber,
  }) {
    return SosSettings(
      shakeToSosEnabled: shakeToSosEnabled ?? this.shakeToSosEnabled,
      hardwareSosEnabled: hardwareSosEnabled ?? this.hardwareSosEnabled,
      countdownSeconds: countdownSeconds ?? this.countdownSeconds,
      soundEnabled: soundEnabled ?? this.soundEnabled,
      vibrationEnabled: vibrationEnabled ?? this.vibrationEnabled,
      customMessage: customMessage ?? this.customMessage,
      autoCallEmergency: autoCallEmergency ?? this.autoCallEmergency,
      emergencyNumber: emergencyNumber ?? this.emergencyNumber,
    );
  }

  /// Available countdown options
  static const List<int> countdownOptions = [3, 5, 10];
}

/// SOS Settings state notifier
class SosSettingsNotifier extends StateNotifier<SosSettings> {
  SosSettingsNotifier() : super(const SosSettings()) {
    _settingsLoaded = _loadSettings();
  }

  late final Future<void> _settingsLoaded;
  Future<void> _hardwareOperation = Future.value();

  static const String _keyHardwareEnabled = 'sos_hardware_enabled';
  static bool get supportsHardwareSos =>
      !GuardianBackend.directDownload &&
      !kIsWeb &&
      defaultTargetPlatform == TargetPlatform.android;

  static const String _keyShakeEnabled = 'sos_shake_enabled';
  static const String _keyCountdown = 'sos_countdown';
  static const String _keySoundEnabled = 'sos_sound_enabled';
  static const String _keyVibrationEnabled = 'sos_vibration_enabled';
  static const String _keyCustomMessage = 'sos_custom_message';
  static const String _keyAutoCall = 'sos_auto_call';
  static const String _keyEmergencyNumber = 'sos_emergency_number';

  static Future<String> readEmergencyNumber() async {
    final prefs = await SharedPreferences.getInstance();
    return _readNumber(prefs);
  }

  static String _readNumber(SharedPreferences prefs) =>
      ValidationUtils.normalizeEmergencyNumber(
          prefs.get(_keyEmergencyNumber) is String
              ? prefs.getString(_keyEmergencyNumber)
              : null) ??
      '';

  /// Load settings from SharedPreferences
  Future<void> _loadSettings() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final emergencyNumber = _readNumber(prefs);

      if (!mounted) return;
      state = SosSettings(
        shakeToSosEnabled: !GuardianBackend.directDownload &&
            (prefs.getBool(_keyShakeEnabled) ?? false),
        countdownSeconds: prefs.getInt(_keyCountdown) ?? 3,
        soundEnabled: prefs.getBool(_keySoundEnabled) ?? true,
        vibrationEnabled: prefs.getBool(_keyVibrationEnabled) ?? true,
        customMessage: prefs.getString(_keyCustomMessage) ?? '',
        autoCallEmergency: !GuardianBackend.directDownload &&
            emergencyNumber.isNotEmpty &&
            (prefs.getBool(_keyAutoCall) ?? false),
        emergencyNumber: emergencyNumber,
      );

      if (supportsHardwareSos &&
          (prefs.getBool(_keyHardwareEnabled) ?? false)) {
        final permission = await Geolocator.checkPermission();
        final hardware = (permission == LocationPermission.whileInUse ||
                permission == LocationPermission.always) &&
            mounted &&
            await SafetyServiceBridge.instance.startService();
        if (mounted) state = state.copyWith(hardwareSosEnabled: hardware);
      }

      Logger.info('⚙️ SOS settings loaded');
    } catch (e) {
      Logger.error('Failed to load SOS settings', e);
    }
  }

  /// Save a setting
  Future<bool> _saveSetting(String key, dynamic value) async {
    try {
      final prefs = await SharedPreferences.getInstance();

      if (value is bool) {
        return await prefs.setBool(key, value);
      } else if (value is int) {
        return await prefs.setInt(key, value);
      } else if (value is String) {
        return await prefs.setString(key, value);
      }
    } catch (e) {
      Logger.error('Failed to save setting $key', e);
    }
    return false;
  }

  Future<bool> setHardwareSosEnabled(bool enabled) {
    final operation = _hardwareOperation.then((_) async {
      await _settingsLoaded;
      try {
        return await _setHardwareSosEnabled(enabled);
      } catch (error) {
        Logger.warning(
            'Could not update hardware monitoring: ${error.runtimeType}');
        return false;
      }
    });
    _hardwareOperation = operation.then<void>((_) {});
    return operation;
  }

  Future<bool> _setHardwareSosEnabled(bool enabled) async {
    if (!mounted) return false;
    if (!supportsHardwareSos) return false;
    final service = SafetyServiceBridge.instance;
    if (enabled) {
      final permission = await Geolocator.requestPermission();
      if (permission != LocationPermission.whileInUse &&
          permission != LocationPermission.always) return false;
      if (!await service.startService()) return false;
    } else {
      if (!await service.stopService()) return false;
    }
    if (!mounted) return false;
    state = state.copyWith(hardwareSosEnabled: enabled);
    await _saveSetting(_keyHardwareEnabled, enabled);
    return true;
  }

  Future<void> refreshHardwareStatus() async {
    if (!supportsHardwareSos) return;
    await _settingsLoaded;
    final operation = _hardwareOperation;
    await operation;
    if (!mounted || !state.hardwareSosEnabled) return;
    final running = await SafetyServiceBridge.instance.isRunning();
    if (mounted && identical(_hardwareOperation, operation) && !running) {
      state = state.copyWith(hardwareSosEnabled: false);
    }
  }

  /// Toggle shake-to-SOS
  Future<void> setShakeToSosEnabled(bool enabled) async {
    state = state.copyWith(shakeToSosEnabled: enabled);
    await _saveSetting(_keyShakeEnabled, enabled);
    Logger.info('⚙️ Shake-to-SOS ${enabled ? "enabled" : "disabled"}');
  }

  /// Set countdown duration
  Future<void> setCountdownSeconds(int seconds) async {
    if (!SosSettings.countdownOptions.contains(seconds)) return;

    state = state.copyWith(countdownSeconds: seconds);
    await _saveSetting(_keyCountdown, seconds);
    Logger.info('⚙️ SOS countdown set to $seconds seconds');
  }

  /// Toggle sound
  Future<void> setSoundEnabled(bool enabled) async {
    state = state.copyWith(soundEnabled: enabled);
    await _saveSetting(_keySoundEnabled, enabled);
  }

  /// Toggle vibration
  Future<void> setVibrationEnabled(bool enabled) async {
    state = state.copyWith(vibrationEnabled: enabled);
    await _saveSetting(_keyVibrationEnabled, enabled);
  }

  /// Set custom message
  Future<void> setCustomMessage(String message) async {
    state = state.copyWith(customMessage: message);
    await _saveSetting(_keyCustomMessage, message);
    Logger.info('⚙️ Custom SOS message updated');
  }

  /// Toggle auto-call emergency
  Future<void> setAutoCallEmergency(bool enabled) async {
    await _settingsLoaded;
    if (!mounted || (enabled && state.emergencyNumber.isEmpty)) return;
    if (await _saveSetting(_keyAutoCall, enabled) && mounted) {
      state = state.copyWith(autoCallEmergency: enabled);
    }
  }

  /// Set emergency number
  Future<bool> setEmergencyNumber(String number) async {
    await _settingsLoaded;
    final normalized = ValidationUtils.normalizeEmergencyNumber(number);
    if (!mounted || normalized == null) return false;
    if (!await _saveSetting(_keyEmergencyNumber, normalized) || !mounted) {
      return false;
    }
    state = state.copyWith(emergencyNumber: normalized);
    return true;
  }

  /// Reset to defaults
  Future<void> resetToDefaults() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_keyShakeEnabled);
    if (supportsHardwareSos) await setHardwareSosEnabled(false);
    await prefs.remove(_keyCountdown);
    await prefs.remove(_keySoundEnabled);
    await prefs.remove(_keyVibrationEnabled);
    await prefs.remove(_keyCustomMessage);
    await prefs.remove(_keyAutoCall);
    await prefs.remove(_keyEmergencyNumber);

    state = const SosSettings();
    Logger.info('⚙️ SOS settings reset to defaults');
  }
}

/// SOS Settings provider
final sosSettingsProvider =
    StateNotifierProvider<SosSettingsNotifier, SosSettings>((ref) {
  return SosSettingsNotifier();
});

/// Shake-to-SOS enabled provider
final shakeToSosEnabledProvider = Provider<bool>((ref) {
  return ref.watch(sosSettingsProvider).shakeToSosEnabled;
});

/// Countdown seconds provider
final sosCountdownSecondsProvider = Provider<int>((ref) {
  return ref.watch(sosSettingsProvider).countdownSeconds;
});
