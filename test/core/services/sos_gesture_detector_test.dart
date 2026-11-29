import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:guardian/core/services/sos_gesture_detector.dart';

void main() {
  test('motion timing uses native timestamps and rejects delayed samples', () {
    final timing = MotionSampleTiming();
    final origin = DateTime.utc(2026);
    Duration? sample(int capturedMs, int deliveredMs) => timing.accept(
          origin.add(Duration(milliseconds: capturedMs)),
          Duration(milliseconds: deliveredMs),
        );

    final first = sample(0, 170);
    final second = sample(180, 190);
    expect(second! - first!, const Duration(milliseconds: 180));
    expect(sample(200, 600), isNull);
    expect(sample(260, 601), isNull);
    expect(sample(600, 625), isNotNull);
  });

  test('three well-separated peaks are required for shake SOS', () {
    final shake = ShakeSosDetector();
    bool sample(int ms, double magnitude) =>
        shake.add(magnitude, 0, 0, Duration(milliseconds: ms));
    expect(sample(0, 9.8), isFalse);
    for (var ms = 20; ms <= 260; ms += 20) {
      expect(sample(ms, 22), isFalse);
    }
    expect(sample(280, 10), isFalse);
    expect(sample(300, 23), isFalse);
    expect(sample(320, 11), isFalse);
    expect(sample(340, 20), isFalse);
    expect(sample(460, 10), isFalse);
    expect(sample(500, 24), isTrue);
    expect(sample(520, 24), isFalse);
  });

  test('shake sequences expire after a gap and reset at session boundaries',
      () {
    final shake = ShakeSosDetector();
    bool sample(int ms, double magnitude) =>
        shake.add(0, magnitude, 0, Duration(milliseconds: ms));
    expect(sample(0, 19), isFalse);
    expect(sample(180, 9.8), isFalse);
    expect(sample(220, 20), isFalse);
    expect(sample(800, 10), isFalse);
    expect(sample(830, 19), isFalse);
    expect(sample(910, 9.8), isFalse);
    shake.reset();
    expect(sample(1070, 24), isFalse);
    expect(sample(1230, 10), isFalse);
    expect(sample(1270, 24), isFalse);
    expect(sample(1300, double.nan), isFalse);
    expect(sample(1400, 10), isFalse);
    expect(sample(1470, 24), isFalse);
  });

  test('isolated peaks spread over more than two seconds do not signal', () {
    final shake = ShakeSosDetector();
    bool sample(int ms, double magnitude) =>
        shake.add(0, 0, magnitude, Duration(milliseconds: ms));
    expect(sample(0, 24), isFalse);
    for (var ms = 100; ms <= 2100; ms += 100) {
      expect(sample(ms, ms == 1000 || ms == 2100 ? 24 : 9.8), isFalse);
    }
  });

  test('a qualified drop sends one signal after the impact', () {
    final drop = DropSosDetector();
    bool sample(int ms, double magnitude) =>
        drop.add(magnitude, 0, 0, Duration(milliseconds: ms));
    expect(sample(0, 9.8), isFalse);
    for (var ms = 20; ms <= 120; ms += 20) {
      expect(sample(ms, 1.3), isFalse);
    }
    expect(sample(150, 9.8), isFalse);
    expect(sample(190, 32), isTrue);
    expect(sample(240, 41), isFalse);
  });

  test('duplicate free-fall samples cannot complete a drop', () {
    final drop = DropSosDetector();
    bool sample(int ms, double magnitude) =>
        drop.add(magnitude, 0, 0, Duration(milliseconds: ms));
    expect(sample(20, 1), isFalse);
    expect(sample(75, 1), isFalse);
    expect(sample(75, 1), isFalse);
    expect(sample(130, 1), isFalse);
    expect(sample(145, 32), isFalse);
  });

  test('a bump, a short dip, and a stale fall cannot signal SOS', () {
    final drop = DropSosDetector();
    bool sample(int ms, double magnitude) =>
        drop.add(0, 0, magnitude, Duration(milliseconds: ms));
    expect(sample(0, 32), isFalse);
    expect(sample(50, 1), isFalse);
    expect(sample(110, 33), isFalse);
    expect(sample(150, 2), isFalse);
    expect(sample(260, 2), isFalse);
    expect(sample(520, 33), isFalse);
  });

  test('a separated dip or a late impact cannot reuse an earlier fall', () {
    final drop = DropSosDetector();
    bool sample(int ms, double magnitude) =>
        drop.add(0, magnitude, 0, Duration(milliseconds: ms));
    for (var ms = 0; ms <= 100; ms += 20) {
      expect(sample(ms, 1), isFalse);
    }
    expect(sample(120, 9.8), isFalse);
    expect(sample(150, 1), isFalse);
    expect(sample(170, 32), isFalse);
    for (var ms = 300; ms <= 400; ms += 20) {
      expect(sample(ms, 2), isFalse);
    }
    expect(sample(450, 10), isFalse);
    expect(sample(510, 34), isFalse);
    for (var ms = 600; ms <= 700; ms += 20) {
      expect(sample(ms, 2), isFalse);
    }
    expect(sample(710, double.nan), isFalse);
    expect(sample(720, 40), isFalse);
  });

  Uint8List audio(int frames, int volume) {
    final samples = frames * LoudSoundSosDetector.sampleRate ~/ 50;
    final data = ByteData(samples * 2);
    for (var i = 0; i < samples; i++) {
      data.setInt16(i * 2, i.isEven ? volume : -volume, Endian.little);
    }
    return data.buffer.asUint8List();
  }

  test('sustained loud audio triggers across fragmented streams', () {
    final sound = LoudSoundSosDetector();
    final chunk = audio(20, 12000);
    expect(sound.add(Uint8List.sublistView(chunk, 0, 365)), isFalse);
    expect(sound.add(Uint8List.sublistView(chunk, 365)), isTrue);
    expect(sound.add(audio(25, 12000)), isFalse);
    expect(sound.add(audio(2, 0)), isFalse);
    expect(sound.add(audio(20, 12000)), isFalse);
    expect(sound.add(audio(5, 0)), isFalse);
    expect(sound.add(audio(20, 12000)), isTrue);
  });

  test('low audio and isolated loud bursts do not signal SOS', () {
    final sound = LoudSoundSosDetector();
    expect(sound.add(audio(40, 2000)), isFalse);
    expect(sound.add(audio(10, 20000)), isFalse);
    expect(sound.add(audio(3, 100)), isFalse);
    expect(sound.add(audio(19, 20000)), isFalse);
  });

  test('a short dip is tolerated while a stream interruption clears the event',
      () {
    final sound = LoudSoundSosDetector();
    expect(sound.add(audio(10, 12000), receivedAt: Duration.zero), isFalse);
    expect(sound.add(audio(2, 0), receivedAt: const Duration(milliseconds: 40)),
        isFalse);
    expect(
        sound.add(audio(10, 12000),
            receivedAt: const Duration(milliseconds: 240)),
        isTrue);
    expect(sound.add(audio(10, 12000), receivedAt: const Duration(seconds: 1)),
        isFalse);
    expect(sound.add(audio(10, 12000), receivedAt: const Duration(seconds: 2)),
        isFalse);
    expect(
        sound.add(audio(10, 12000),
            receivedAt: const Duration(milliseconds: 2200)),
        isTrue);
  });

  test('constant offset audio does not register as a loud sound', () {
    final sound = LoudSoundSosDetector();
    final chunk = ByteData(2 * LoudSoundSosDetector.sampleRate);
    for (var byte = 0; byte < chunk.lengthInBytes; byte += 2) {
      chunk.setInt16(byte, 20000, Endian.little);
    }
    expect(sound.add(chunk.buffer.asUint8List()), isFalse);
  });
}
