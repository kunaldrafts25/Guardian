import 'dart:async';
import 'dart:typed_data' show Endian;

import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guardian/core/providers/auth_provider.dart';
import 'package:guardian/core/providers/contacts_provider.dart';
import 'package:guardian/core/providers/emergency_provider.dart';
import 'package:guardian/core/providers/sos_settings_provider.dart';
import 'package:guardian/core/providers/sos_trigger_provider.dart';
import 'package:guardian/core/services/sos_service.dart';
import 'package:guardian/features/settings/presentation/screens/sos_settings_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _DelayedContacts extends ContactsNotifier {
  final loaded = Completer<void>();

  @override
  Future<void> get ready => loaded.future;
}

Future<void> _sendHardwarePanic() async {
  const codec = StandardMethodCodec();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  await messenger.handlePlatformMessage(
    'com.guardian/emergency',
    codec.encodeMethodCall(const MethodCall('onHardwarePanic')),
    null,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('practice captures taps and Android panic without starting an SOS',
      () async {
    SharedPreferences.setMockInitialValues({});
    final auth = MockFirebaseAuth(signedIn: true);
    final container = ProviderContainer(overrides: [
      firebaseAuthProvider.overrideWithValue(auth),
      sosTapElapsedProvider.overrideWithValue(() => Duration.zero),
    ]);
    addTearDown(container.dispose);
    await container.read(authStateProvider.future);
    final trigger = container.read(sosTriggerProvider.notifier);
    final emergency = container.read(emergencyProvider.notifier);

    expect(trigger.beginPractice(), isTrue);
    for (var i = 0; i < 3; i++) {
      trigger.registerTap(practiceOnly: true);
    }
    expect(container.read(sosTriggerProvider).practiceSignal,
        SosTriggerSource.tripleTap);
    expect(container.read(emergencyProvider).state, SosState.idle);
    await _sendHardwarePanic();
    expect(container.read(sosTriggerProvider).practiceSignal,
        SosTriggerSource.hardware);
    expect(container.read(emergencyProvider).state, SosState.idle);

    trigger.endPractice();
    for (var i = 0; i < 3; i++) {
      trigger.registerTap(practiceOnly: true);
    }
    expect(container.read(emergencyProvider).state, SosState.idle);
    for (var i = 0; i < 3; i++) {
      trigger.registerTap();
    }
    expect(container.read(emergencyProvider).countdownSource,
        SosTriggerSource.tripleTap);
    expect(trigger.beginPractice(), isFalse);
    emergency.cancelCountdown();
  });

  test('a native hardware gesture starts an SOS after exiting practice',
      () async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final auth = MockFirebaseAuth(signedIn: true);
    final contacts = _DelayedContacts();
    final container = ProviderContainer(overrides: [
      firebaseAuthProvider.overrideWithValue(auth),
      contactsProvider.overrideWith((_) => contacts),
    ]);
    addTearDown(container.dispose);
    await container.read(authStateProvider.future);
    final trigger = container.read(sosTriggerProvider.notifier);
    expect(trigger.beginPractice(), isTrue);
    trigger.endPractice();

    await _sendHardwarePanic();
    expect(container.read(sosTriggerProvider).practiceActive, isFalse);
    expect(container.read(emergencyProvider).state, SosState.triggering);

    await auth.signOut();
    await container.pump();
    contacts.loaded.complete();
    await container.pump();
    expect(container.read(emergencyProvider).state, SosState.idle);
  });

  test('practice handles shake and drop while live motion starts a countdown',
      () async {
    SharedPreferences.setMockInitialValues({});
    final auth = MockFirebaseAuth(signedIn: true);
    final container = ProviderContainer(overrides: [
      firebaseAuthProvider.overrideWithValue(auth),
    ]);
    const motion =
        MethodChannel('dev.fluttercommunity.plus/sensors/accelerometer');
    const sampling = MethodChannel('dev.fluttercommunity.plus/sensors/method');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(motion, (_) async => null);
    messenger.setMockMethodCallHandler(sampling, (_) async => null);
    addTearDown(() {
      container.dispose();
      messenger.setMockMethodCallHandler(motion, null);
      messenger.setMockMethodCallHandler(sampling, null);
    });
    await container.read(authStateProvider.future);
    final settings = container.read(sosSettingsProvider.notifier);
    final trigger = container.read(sosTriggerProvider.notifier);
    await settings.setShakeToSosEnabled(true);

    var sensorTime = DateTime.now().microsecondsSinceEpoch;
    Future<void> sample(double magnitude, {int afterMs = 20}) async {
      sensorTime += afterMs * Duration.microsecondsPerMillisecond;
      await messenger.handlePlatformMessage(
        motion.name,
        motion.codec.encodeSuccessEnvelope(
            [magnitude, 0.0, 0.0, sensorTime.toDouble()]),
        null,
      );
    }

    Future<void> threeShakes() async {
      for (var i = 0; i < 3; i++) {
        await sample(10, afterMs: 160);
        await sample(22);
      }
    }

    expect(trigger.beginPractice(), isTrue);
    await threeShakes();
    final practice = container.read(sosTriggerProvider);
    expect(practice.shakeDetectionActive, isTrue);
    expect(practice.practiceSignal, SosTriggerSource.shake);
    expect(container.read(emergencyProvider).state, SosState.idle);
    trigger.endPractice();
    trigger.setSensorsVisible(false);
    await threeShakes();
    expect(container.read(sosTriggerProvider).shakeDetectionActive, isFalse);
    expect(container.read(emergencyProvider).state, SosState.idle);

    trigger.setSensorsVisible(true);
    await threeShakes();
    expect(container.read(emergencyProvider).countdownSource,
        SosTriggerSource.shake);
    container.read(emergencyProvider.notifier).cancelCountdown();

    await settings.setShakeToSosEnabled(false);
    Future<void> drop() async {
      for (var i = 0; i < 6; i++) {
        await sample(1, afterMs: 24);
      }
      await sample(34);
    }

    expect(trigger.beginPractice(), isTrue);
    trigger.setImpactDetection(true);
    await sample(10);
    final lastFreshSample = sensorTime;
    sensorTime -= 600 * Duration.microsecondsPerMillisecond;
    await drop();
    expect(container.read(sosTriggerProvider).practiceSignal, isNull);
    sensorTime = lastFreshSample;
    await drop();
    expect(container.read(sosTriggerProvider).practiceSignal,
        SosTriggerSource.impact);
    expect(container.read(emergencyProvider).state, SosState.idle);
    trigger.endPractice();
    expect(container.read(sosTriggerProvider).impactDetectionActive, isFalse);

    trigger.setImpactDetection(true);
    await drop();
    expect(container.read(emergencyProvider).countdownSource,
        SosTriggerSource.impact);
    container.read(emergencyProvider.notifier).cancelCountdown();
    trigger.setSensorsVisible(false);
    expect(container.read(sosTriggerProvider).impactDetectionActive, isFalse);
  });

  testWidgets('SOS settings opens practice and shows a successful tap test',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final auth = MockFirebaseAuth(signedIn: true);
    var tapElapsed = Duration.zero;
    final container = ProviderContainer(overrides: [
      firebaseAuthProvider.overrideWithValue(auth),
      sosTapElapsedProvider.overrideWithValue(() => tapElapsed),
    ]);
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(home: SosSettingsScreen()),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Practise SOS triggers'));
    await tester.pumpAndSettle();
    expect(find.text('SOS practice'), findsOneWidget);
    await tester.tap(find.text('Tap three times to test'));
    await tester.pump();
    expect(find.text('1 of 3 taps'), findsOneWidget);
    tapElapsed += const Duration(seconds: 2);
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('Waiting for a practice gesture'), findsOneWidget);
    for (var i = 0; i < 3; i++) {
      tapElapsed += const Duration(milliseconds: 100);
      await tester.tap(find.text('Tap three times to test'));
      await tester.pump(const Duration(milliseconds: 100));
      if (i < 2) expect(find.text('${i + 1} of 3 taps'), findsOneWidget);
    }
    expect(find.text('Three taps detected'), findsOneWidget);
    expect(container.read(emergencyProvider).state, SosState.idle);

    await tester.tap(find.text('Exit practice'));
    await tester.pumpAndSettle();
    expect(find.text('SOS practice'), findsNothing);
    expect(container.read(sosTriggerProvider).practiceActive, isFalse);
  });

  test('elapsed tap guard rejects a late third tap even before reset timer runs',
      () async {
    SharedPreferences.setMockInitialValues({});
    final auth = MockFirebaseAuth(signedIn: true);
    var tapElapsed = Duration.zero;
    final container = ProviderContainer(overrides: [
      firebaseAuthProvider.overrideWithValue(auth),
      sosTapElapsedProvider.overrideWithValue(() => tapElapsed),
    ]);
    addTearDown(container.dispose);
    await container.read(authStateProvider.future);
    final trigger = container.read(sosTriggerProvider.notifier);
    expect(trigger.beginPractice(), isTrue);
    trigger.registerTap(practiceOnly: true);
    tapElapsed = const Duration(milliseconds: 500);
    trigger.registerTap(practiceOnly: true);
    expect(container.read(sosTriggerProvider).tapCount, 2);

    // The underlying real Timer has not run within this synchronous block.
    // Verify the elapsed-time guard independently of timer scheduling.
    tapElapsed = const Duration(milliseconds: 2001);
    trigger.registerTap(practiceOnly: true);
    expect(container.read(sosTriggerProvider).tapCount, 1);
    expect(container.read(sosTriggerProvider).practiceSignal, isNull);
    expect(container.read(emergencyProvider).state, SosState.idle);

    tapElapsed += const Duration(milliseconds: 100);
    trigger.registerTap(practiceOnly: true);
    expect(container.read(sosTriggerProvider).tapCount, 2);
    tapElapsed += const Duration(milliseconds: 100);
    trigger.registerTap(practiceOnly: true);
    expect(container.read(sosTriggerProvider).practiceSignal,
        SosTriggerSource.tripleTap);
    expect(container.read(emergencyProvider).state, SosState.idle);
  });

  test('taps from different Emergency screens do not complete a gesture',
      () async {
    SharedPreferences.setMockInitialValues({});
    final auth = MockFirebaseAuth(signedIn: true);
    final container = ProviderContainer(overrides: [
      firebaseAuthProvider.overrideWithValue(auth),
      sosTapElapsedProvider.overrideWithValue(() => Duration.zero),
    ]);
    addTearDown(container.dispose);
    await container.read(authStateProvider.future);
    final trigger = container.read(sosTriggerProvider.notifier);
    final first = Object();
    final second = Object();
    trigger.registerTap(surface: first);
    trigger.registerTap(surface: first);
    trigger.registerTap(surface: second);
    expect(container.read(emergencyProvider).state, SosState.idle);
    expect(container.read(sosTriggerProvider).tapCount, 1);
    trigger.registerTap(surface: second);
    trigger.registerTap(surface: second);
    expect(container.read(emergencyProvider).countdownSource,
        SosTriggerSource.tripleTap);
    container.read(emergencyProvider.notifier).cancelCountdown();
  });

  test('microphone practice stays local and rapid rearming waits for disposal',
      () async {
    SharedPreferences.setMockInitialValues({});
    final auth = MockFirebaseAuth(signedIn: true);
    final container = ProviderContainer(overrides: [
      firebaseAuthProvider.overrideWithValue(auth),
    ]);
    await container.read(authStateProvider.future);
    final trigger = container.read(sosTriggerProvider.notifier);
    const platform = MethodChannel('com.llfbandit.record/messages');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final recorders = <String>[];
    final events = <MethodChannel>[];
    final disposing = Completer<void>();
    final released = Completer<void>();
    messenger.setMockMethodCallHandler(platform, (call) async {
      final id = (call.arguments as Map)['recorderId'] as String;
      if (call.method == 'create') {
        recorders.add(id);
        for (final path in ['events', 'eventsRecord']) {
          final channel = MethodChannel('com.llfbandit.record/$path/$id');
          events.add(channel);
          messenger.setMockMethodCallHandler(channel, (_) async => null);
        }
      }
      if (call.method == 'hasPermission') return true;
      if (call.method == 'dispose' && id == recorders.first) {
        disposing.complete();
        await released.future;
      }
      return null;
    });
    addTearDown(() async {
      if (!released.isCompleted) released.complete();
      await trigger.setLoudSoundDetection(false);
      container.dispose();
      messenger.setMockMethodCallHandler(platform, null);
      for (final channel in events) {
        messenger.setMockMethodCallHandler(channel, null);
      }
    });

    Future<void> loudSample(String id) async {
      const codec = StandardMethodCodec();
      final data = ByteData(12800);
      for (var sample = 0; sample < 6400; sample++) {
        data.setInt16(
            sample * 2, sample.isEven ? 16000 : -16000, Endian.little);
      }
      await messenger.handlePlatformMessage(
          'com.llfbandit.record/eventsRecord/$id',
          codec.encodeSuccessEnvelope(data.buffer.asUint8List()),
          null);
      await Future<void>.delayed(Duration.zero);
    }

    expect(trigger.beginPractice(), isTrue);
    expect(await trigger.setLoudSoundDetection(true), isTrue);
    await loudSample(recorders.single);
    expect(container.read(sosTriggerProvider).practiceSignal,
        SosTriggerSource.loudSound);
    expect(container.read(emergencyProvider).state, SosState.idle);

    final stop = trigger.setLoudSoundDetection(false);
    await disposing.future;
    final restart = trigger.setLoudSoundDetection(true);
    await Future<void>.delayed(Duration.zero);
    expect(recorders, hasLength(1));
    released.complete();
    expect(await stop, isTrue);
    expect(await restart, isTrue);
    expect(recorders, hasLength(2));

    trigger.endPractice();
    expect(await trigger.setLoudSoundDetection(true), isTrue);
    await loudSample(recorders.last);
    expect(container.read(emergencyProvider).countdownSource,
        SosTriggerSource.loudSound);
    container.read(emergencyProvider.notifier).cancelCountdown();
    trigger.setSensorsVisible(false);
    expect(container.read(sosTriggerProvider).loudSoundActive, isFalse);
  });
}
