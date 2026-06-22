import 'dart:math' as math;
import 'dart:typed_data';

/// Uses the native sample time and measures excess delivery delay against
/// the fastest observed sample on this subscription's monotonic clock.
class MotionSampleTiming {
  static const _maximumExtraDelay = Duration(milliseconds: 250);
  Duration? _minimumDeliveryOffset;

  Duration? accept(DateTime timestamp, Duration receivedAt) {
    final sampleTime = Duration(microseconds: timestamp.microsecondsSinceEpoch);
    final offset = receivedAt - sampleTime;
    final minimum = _minimumDeliveryOffset;
    if (minimum == null || offset < minimum) {
      _minimumDeliveryOffset = offset;
    } else if (offset - minimum > _maximumExtraDelay) {
      return null;
    }
    return sampleTime;
  }
}

/// Count distinct motion peaks, with a return below the threshold between them.
class ShakeSosDetector {
  static const _window = Duration(seconds: 2);
  static const _minimumSpacing = Duration(milliseconds: 150);
  static const _maximumSampleGap = Duration(milliseconds: 500);
  Duration? _lastSample;
  Duration? _firstPeak;
  Duration? _lastPeak;
  int _peaks = 0;
  bool _aboveThreshold = false;

  bool add(double x, double y, double z, Duration at) {
    final magnitude = math.sqrt(x * x + y * y + z * z);
    final previousSample = _lastSample;
    if (!magnitude.isFinite ||
        (previousSample != null && at < previousSample)) {
      reset();
      return false;
    }
    if (at == previousSample) return false;
    if (previousSample != null && at - previousSample > _maximumSampleGap) {
      reset();
    }
    _lastSample = at;

    if (magnitude <= 12) _aboveThreshold = false;
    if (magnitude < 16 || _aboveThreshold) return false;
    _aboveThreshold = true;
    final previousPeak = _lastPeak;
    if (previousPeak != null && at - previousPeak < _minimumSpacing) {
      return false;
    }
    _lastPeak = at;
    if (_firstPeak == null || at - _firstPeak! > _window) {
      _firstPeak = at;
      _peaks = 0;
    }
    if (++_peaks < 3) return false;
    _firstPeak = null;
    _peaks = 0;
    return true;
  }

  void reset() {
    _lastSample = null;
    _firstPeak = null;
    _lastPeak = null;
    _peaks = 0;
    _aboveThreshold = false;
  }
}

/// Detect a short period of free fall followed by a sharp impact.
class DropSosDetector {
  static const _maximumSampleGap = Duration(milliseconds: 100);
  static const _impactWindow = Duration(milliseconds: 100);
  Duration? _lastSample;
  Duration? _fallStarted;
  Duration? _lastFreeFall;
  int _fallSamples = 0;
  bool _leftFreeFall = false;

  bool add(double x, double y, double z, Duration at) {
    final magnitude = math.sqrt(x * x + y * y + z * z);
    final previous = _lastSample;
    if (!magnitude.isFinite || (previous != null && at < previous)) {
      reset();
      return false;
    }
    if (at == previous) return false;
    if (previous != null && at - previous > _maximumSampleGap) _resetFall();
    _lastSample = at;

    if (magnitude < 3) {
      if (_leftFreeFall) _resetFall();
      _fallStarted ??= at;
      _lastFreeFall = at;
      _fallSamples++;
      return false;
    }

    final last = _lastFreeFall;
    if (last == null) return false;
    final duration = last - _fallStarted!;
    if (_fallSamples < 4 ||
        duration < const Duration(milliseconds: 100) ||
        duration > const Duration(milliseconds: 1200) ||
        at - last > _impactWindow) {
      _resetFall();
      return false;
    }
    if (magnitude >= 25) {
      _resetFall();
      return true;
    }
    _leftFreeFall = true;
    return false;
  }

  void reset() {
    _lastSample = null;
    _resetFall();
  }

  void _resetFall() {
    _fallStarted = null;
    _lastFreeFall = null;
    _fallSamples = 0;
    _leftFreeFall = false;
  }
}

/// Checks PCM audio locally in fixed 20 ms frames. Audio is not stored.
class LoudSoundSosDetector {
  static const sampleRate = 16000;
  static const _samplesPerFrame = sampleRate ~/ 50;
  static const _threshold = 0.0251188643151; // -16 dB relative to full scale.
  static const _maximumStreamGap = Duration(milliseconds: 250);
  Duration? _lastDelivery;
  int? _lowByte;
  int _samples = 0;
  int _sum = 0;
  int _squares = 0;
  int _loudFrames = 0;
  int _gapFrames = 0;
  int _quietFrames = 0;
  bool _armed = true;

  bool add(Uint8List bytes, {Duration? receivedAt}) {
    if (bytes.isEmpty) return false;
    if (receivedAt != null) {
      final previous = _lastDelivery;
      final duration = Duration(
          microseconds: bytes.length *
              Duration.microsecondsPerSecond ~/
              (sampleRate * 2));
      if (previous != null &&
          (receivedAt < previous ||
              receivedAt - previous > duration + _maximumStreamGap)) {
        _lowByte = null;
        _samples = 0;
        _sum = 0;
        _squares = 0;
        _loudFrames = 0;
        _gapFrames = 0;
        _quietFrames = 0;
        _armed = true;
      }
      _lastDelivery = receivedAt;
    }
    var triggered = false;
    for (final byte in bytes) {
      final low = _lowByte;
      if (low == null) {
        _lowByte = byte;
        continue;
      }
      _lowByte = null;
      final unsigned = low | (byte << 8);
      final sample = unsigned >= 32768 ? unsigned - 65536 : unsigned;
      _sum += sample;
      _squares += sample * sample;
      _samples++;
      if (_samples != _samplesPerFrame) continue;
      final mean = _sum / _samplesPerFrame;
      final power =
          (_squares / _samplesPerFrame - mean * mean) / (32768 * 32768);
      if (power < _threshold) {
        _quietFrames++;
        if (_loudFrames > 0 && ++_gapFrames > 2) {
          _loudFrames = 0;
          _gapFrames = 0;
        }
        if (_quietFrames >= 5) _armed = true;
      } else {
        _quietFrames = 0;
        if (_armed && ++_loudFrames >= 20) {
          _armed = false;
          _loudFrames = 0;
          _gapFrames = 0;
          triggered = true;
        }
      }
      _samples = 0;
      _sum = 0;
      _squares = 0;
    }
    return triggered;
  }
}
