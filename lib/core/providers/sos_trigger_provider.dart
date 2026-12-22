/*
 * Guardian 2.0 - Women's Safety App
 * © 2025 All Rights Reserved - Kunal Singh
 * 
 * SOS Trigger Provider - Manages all SOS trigger sources
 * 
 * Integrates:
 * - Shake detection
 * - Triple-tap screen detection
 * - Voice command triggers
 */

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:guardian/core/providers/auth_provider.dart';
import 'package:guardian/core/providers/emergency_provider.dart';
import 'package:guardian/core/providers/sos_settings_provider.dart';
import 'package:guardian/core/services/sos_service.dart';
import 'package:guardian/core/services/guardian_backend.dart';
import 'package:guardian/core/services/sos_gesture_detector.dart';
import 'package:guardian/core/services/safety_service_bridge.dart';
import 'package:guardian/core/utils/logger.dart';
import 'package:record/record.dart';
import 'package:sensors_plus/sensors_plus.dart';

/// State for SOS triggers
class SosTriggerState {
  final bool shakeDetectionActive;
  final bool loudSoundActive;
  final bool impactDetectionActive;
  final bool practiceActive;
  final SosTriggerSource? practiceSignal;
  final bool isEnabled;
  final int tapCount;

  const SosTriggerState({
    this.shakeDetectionActive = false,
    this.loudSoundActive = false,
    this.impactDetectionActive = false,
    this.practiceActive = false,
    this.practiceSignal,
    this.isEnabled = true,
    this.tapCount = 0,
  });

  SosTriggerState copyWith({
    bool? shakeDetectionActive,
    bool? loudSoundActive,
    bool? impactDetectionActive,
    bool? practiceActive,
    SosTriggerSource? practiceSignal,
    bool clearPracticeSignal = false,
    bool? isEnabled,
    int? tapCount,
  }) {
    return SosTriggerState(
      shakeDetectionActive: shakeDetectionActive ?? this.shakeDetectionActive,
      loudSoundActive: loudSoundActive ?? this.loudSoundActive,
      impactDetectionActive:
          impactDetectionActive ?? this.impactDetectionActive,
      practiceActive: practiceActive ?? this.practiceActive,
      practiceSignal:
          clearPracticeSignal ? null : practiceSignal ?? this.practiceSignal,
      isEnabled: isEnabled ?? this.isEnabled,
      tapCount: tapCount ?? this.tapCount,
    );
  }
}

/// SOS Trigger Notifier - Central hub for all SOS triggers
class SosTriggerNotifier extends StateNotifier<SosTriggerState> {
  final Ref _ref;
  SafetyServiceBridge? _bridge;

  static bool get supportsSensorTriggers =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);
  bool _sensorsVisible = true;
  bool _startingSound = false;
  int _soundGeneration = 0;
  int _impactGeneration = 0;
  int _shakeGeneration = 0;
  final _shakeDetector = ShakeSosDetector();
  AudioRecorder? _recorder;
  Future<void> _soundShutdown = Future.value();
  StreamSubscription<Uint8List>? _audioSamples;
  StreamSubscription<AccelerometerEvent>? _impactSamples;
  StreamSubscription<AccelerometerEvent>? _shakeSamples;

  // Multi-tap settings
  static const int _tapsRequired = 3;
  static const Duration _tapWindow = Duration(seconds: 2);
  final Duration Function() _tapElapsed;
  Duration? _firstTap;
  Object? _tapSurface;
  Timer? _tapResetTimer;

  SosTriggerNotifier(this._ref, {Duration Function()? tapElapsed})
      : _tapElapsed = tapElapsed ?? _newTapClock(),
        super(const SosTriggerState()) {
    Logger.info('🔧 SosTriggerNotifier initializing...');
    _initializeTriggers();
    _wireHardwarePanic();
    _ref.listen(currentUserProvider.select((user) => user?.uid), (_, __) {
      endPractice();
      _shakeDetector.reset();
      resetTapCount();
      setImpactDetection(false);
      unawaited(setLoudSoundDetection(false));
    });
  }

  static Duration Function() _newTapClock() {
    final clock = Stopwatch()..start();
    return () => clock.elapsed;
  }

  bool beginPractice() {
    final emergency = _ref.read(emergencyProvider).state;
    if (state.practiceActive ||
        (emergency != SosState.idle && emergency != SosState.error)) {
      return false;
    }
    resetTapCount();
    _shakeDetector.reset();
    setImpactDetection(false);
    unawaited(setLoudSoundDetection(false));
    state = state.copyWith(practiceActive: true, clearPracticeSignal: true);
    return true;
  }

  void endPractice() {
    if (!mounted || !state.practiceActive) return;
    resetTapCount();
    _shakeDetector.reset();
    setImpactDetection(false);
    unawaited(setLoudSoundDetection(false));
    state = state.copyWith(practiceActive: false, clearPracticeSignal: true);
  }

  void setSensorsVisible(bool visible) {
    _sensorsVisible = visible;
    if (!visible) {
      resetTapCount();
      stopShakeDetection();
      setImpactDetection(false);
      unawaited(setLoudSoundDetection(false));
    } else if (_ref.read(sosSettingsProvider).shakeToSosEnabled) {
      startShakeDetection();
    }
  }

  void setImpactDetection(bool enabled) {
    if (!enabled) {
      _impactGeneration++;
      unawaited(_impactSamples?.cancel());
      _impactSamples = null;
      if (mounted && state.impactDetectionActive) {
        state = state.copyWith(impactDetectionActive: false);
      }
      return;
    }
    if (!supportsSensorTriggers ||
        !_sensorsVisible ||
        _impactSamples != null ||
        !state.isEnabled) return;
    final detector = DropSosDetector();
    final clock = Stopwatch()..start();
    final timing = MotionSampleTiming();
    final generation = ++_impactGeneration;
    _impactSamples =
        accelerometerEventStream(samplingPeriod: SensorInterval.gameInterval)
            .listen((event) {
      if (!mounted ||
          generation != _impactGeneration ||
          !state.impactDetectionActive) return;
      final sample = timing.accept(event.timestamp, clock.elapsed);
      if (sample == null) {
        detector.reset();
      } else if (detector.add(event.x, event.y, event.z, sample)) {
        _handleSignal(SosTriggerSource.impact, countdown: true);
      }
    }, onError: (Object _) {
      if (generation == _impactGeneration) setImpactDetection(false);
    }, onDone: () {
      if (generation == _impactGeneration) setImpactDetection(false);
    });
    state = state.copyWith(impactDetectionActive: true);
  }

  Future<bool> setLoudSoundDetection(bool enabled) async {
    if (!enabled) {
      _soundGeneration++;
      final samples = _audioSamples;
      final recorder = _recorder;
      _audioSamples = null;
      _recorder = null;
      _soundShutdown = _soundShutdown.then((_) async {
        try {
          await samples?.cancel();
        } catch (error) {
          Logger.warning(
              'Could not unsubscribe from audio samples: ${error.runtimeType}');
        } finally {
          await _disposeRecorder(recorder);
        }
      });
      if (mounted && state.loudSoundActive) {
        state = state.copyWith(loudSoundActive: false);
      }
      await _soundShutdown;
      return true;
    }
    if (!supportsSensorTriggers ||
        !_sensorsVisible ||
        _startingSound ||
        !state.isEnabled) return false;
    if (_recorder != null) return true;
    _startingSound = true;
    final generation = ++_soundGeneration;
    AudioRecorder? recorder;
    var started = false;
    bool current() =>
        mounted && _sensorsVisible && generation == _soundGeneration;
    try {
      await _soundShutdown;
      if (!current()) return false;
      final input = recorder = AudioRecorder();
      if (!await input.hasPermission() || !current()) return false;
      final stream = await input.startStream(const RecordConfig(
        encoder: AudioEncoder.pcm16bits,
        sampleRate: LoudSoundSosDetector.sampleRate,
        numChannels: 1,
      ));
      if (!current()) return false;
      final detector = LoudSoundSosDetector();
      final clock = Stopwatch()..start();
      _audioSamples = stream.listen((data) {
        if (current() && detector.add(data, receivedAt: clock.elapsed)) {
          _handleSignal(SosTriggerSource.loudSound, countdown: true);
        }
      }, onError: (Object _) {
        if (current()) unawaited(setLoudSoundDetection(false));
      }, onDone: () {
        if (current()) unawaited(setLoudSoundDetection(false));
      });
      _recorder = input;
      started = true;
      state = state.copyWith(loudSoundActive: true);
      return true;
    } catch (error) {
      Logger.warning(
          'Loud sound monitoring could not start: ${error.runtimeType}');
      return false;
    } finally {
      if (!started) await _disposeRecorder(recorder);
      _startingSound = false;
    }
  }

  Future<void> _disposeRecorder(AudioRecorder? recorder) async {
    if (recorder == null) return;
    try {
      await recorder.dispose();
    } catch (error) {
      Logger.warning('Could not release the microphone: ${error.runtimeType}');
    }
  }

  /// Route Android's screen-state shortcut to practice or the live alert.
  void _wireHardwarePanic() {
    if (kIsWeb) return;
    _bridge = SafetyServiceBridge.instance;
    _bridge!.onHardwarePanic = () {
      Logger.info('Hardware panic signal received');
      _handleSignal(SosTriggerSource.hardware);
    };
  }

  /// Initialize all trigger sources based on settings
  void _initializeTriggers() {
    if (!supportsSensorTriggers) return;

    final settings = _ref.read(sosSettingsProvider);
    Logger.info('📱 SOS Settings - Shake: ${settings.shakeToSosEnabled}');

    // Initialize shake detection
    if (settings.shakeToSosEnabled) {
      startShakeDetection();
    }

    // Listen for settings changes
    _ref.listen<SosSettings>(sosSettingsProvider, (previous, next) {
      Logger.info('📱 SOS Settings changed - Shake: ${next.shakeToSosEnabled}');
      if (previous?.shakeToSosEnabled != next.shakeToSosEnabled) {
        if (next.shakeToSosEnabled) {
          startShakeDetection();
        } else {
          stopShakeDetection();
        }
      }
    });
  }

  // ============ SHAKE DETECTION ============

  /// Start listening for shake gestures
  void startShakeDetection() {
    if (!supportsSensorTriggers ||
        !_sensorsVisible ||
        _shakeSamples != null ||
        !state.isEnabled) {
      return;
    }
    final clock = Stopwatch()..start();
    final timing = MotionSampleTiming();
    final generation = ++_shakeGeneration;
    _shakeSamples =
        accelerometerEventStream(samplingPeriod: SensorInterval.gameInterval)
            .listen((event) {
      if (!mounted || generation != _shakeGeneration) return;
      final sample = timing.accept(event.timestamp, clock.elapsed);
      if (sample == null) {
        _shakeDetector.reset();
        return;
      }
      if (!state.shakeDetectionActive) {
        state = state.copyWith(shakeDetectionActive: true);
      }
      if (_shakeDetector.add(event.x, event.y, event.z, sample)) {
        _handleSignal(SosTriggerSource.shake, countdown: true);
      }
    }, onError: (Object _) {
      if (generation == _shakeGeneration) stopShakeDetection();
    }, onDone: () {
      if (generation == _shakeGeneration) stopShakeDetection();
    });
  }

  /// Stop shake detection
  void stopShakeDetection() {
    _shakeGeneration++;
    unawaited(_shakeSamples?.cancel());
    _shakeSamples = null;
    _shakeDetector.reset();
    if (mounted && state.shakeDetectionActive) {
      state = state.copyWith(shakeDetectionActive: false);
    }
  }

  // ============ MULTI-TAP DETECTION ============

  /// Register a screen tap - call this from UI
  void registerTap({bool practiceOnly = false, Object? surface}) {
    if (!state.isEnabled || practiceOnly != state.practiceActive) return;
    final now = _tapElapsed();
    final firstTap = _firstTap;

    // Reset if tap window expired
    if (firstTap == null ||
        now - firstTap > _tapWindow ||
        !identical(surface, _tapSurface)) {
      _tapResetTimer?.cancel();
      _firstTap = now;
      _tapSurface = surface;
      _tapResetTimer = Timer(_tapWindow, resetTapCount);
      state = state.copyWith(tapCount: 1);
      Logger.debug('👆 Tap 1/$_tapsRequired');
      return;
    }

    // Increment tap count
    final newCount = state.tapCount + 1;
    state = state.copyWith(tapCount: newCount);
    Logger.info('👆 Tap $newCount/$_tapsRequired');

    // Check if threshold reached
    if (newCount >= _tapsRequired) {
      Logger.info('🚨🚨🚨 MULTI-TAP TRIGGERED ($newCount taps)!');
      resetTapCount();
      _handleSignal(SosTriggerSource.tripleTap, countdown: true);
    }
  }

  /// Reset tap counter
  void resetTapCount() {
    _tapResetTimer?.cancel();
    _tapResetTimer = null;
    _firstTap = null;
    _tapSurface = null;
    if (state.tapCount != 0) state = state.copyWith(tapCount: 0);
  }

  bool isTapSurface(Object surface) => identical(surface, _tapSurface);

  // ============ COMMON TRIGGER LOGIC ============

  void _handleSignal(SosTriggerSource source, {bool countdown = false}) {
    if (!mounted) return;
    if (state.practiceActive) {
      state = state.copyWith(practiceSignal: source);
      return;
    }
    if (GuardianBackend.directDownload && source != SosTriggerSource.tripleTap)
      return;
    final emergency = _ref.read(emergencyProvider.notifier);
    if (countdown) {
      emergency.startGestureCountdown(source);
      return;
    }
    if (source == SosTriggerSource.hardware) {
      unawaited(emergency.triggerFromHardwarePanic());
      return;
    }
    final emergencyState = _ref.read(emergencyProvider);

    if (emergencyState.isActive) {
      Logger.info('SOS already active, ignoring trigger');
      return;
    }

    if (emergencyState.state == SosState.countdown) {
      Logger.info('Countdown already in progress, ignoring trigger');
      return;
    }

    unawaited(emergency.triggerEmergency(source: source));
  }

  /// Enable/disable all triggers
  void setEnabled(bool enabled) {
    state = state.copyWith(isEnabled: enabled);

    if (enabled) {
      final settings = _ref.read(sosSettingsProvider);
      if (settings.shakeToSosEnabled) {
        startShakeDetection();
      }
    } else {
      resetTapCount();
      stopShakeDetection();
      setImpactDetection(false);
      unawaited(setLoudSoundDetection(false));
    }
  }

  @override
  void dispose() {
    _tapResetTimer?.cancel();
    unawaited(_impactSamples?.cancel());
    _impactSamples = null;
    unawaited(setLoudSoundDetection(false));
    stopShakeDetection();
    _bridge?.onHardwarePanic = null;
    super.dispose();
  }
}

/// Optional elapsed-time source for deterministic gesture tests. Production
/// leaves this unset so each notifier starts its own fresh Stopwatch exactly
/// as before; tests can synchronize the guard with their controlled Timer.
final sosTapElapsedProvider = Provider<Duration Function()?>((ref) => null);

/// SOS Trigger provider
final sosTriggerProvider =
    StateNotifierProvider<SosTriggerNotifier, SosTriggerState>((ref) {
  return SosTriggerNotifier(ref, tapElapsed: ref.watch(sosTapElapsedProvider));
});
