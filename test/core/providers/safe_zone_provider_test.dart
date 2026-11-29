import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:guardian/core/models/safe_zone_model.dart';
import 'package:guardian/core/models/user_model.dart';
import 'package:guardian/core/providers/auth_provider.dart';
import 'package:guardian/core/providers/contacts_provider.dart';
import 'package:guardian/core/providers/safe_zone_provider.dart';
import 'package:guardian/core/providers/settings_provider.dart';
import 'package:guardian/core/services/notification_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const key = 'safe_zones_test';
  final first = SafeZone(
    id: 'first',
    name: 'Equator zone',
    latitude: 0,
    longitude: 5,
    notifyOnExit: false,
    createdAt: DateTime.utc(2026),
  );

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues(
        {'location_mode': LocationMode.guardian.index});
  });

  ProviderContainer create({
    Stream<Position> Function()? positions,
    SafeZoneExitSender sendExit = NotificationService.sendExitSafeZone,
    DateTime Function() now = DateTime.now,
  }) {
    final container = ProviderContainer(overrides: [
      currentUserProvider.overrideWithValue(null),
      safeZoneProvider.overrideWith((ref) => SafeZoneNotifier(
            ref,
            key,
            checkPermission: () async => positions == null
                ? LocationPermission.denied
                : LocationPermission.whileInUse,
            positions: positions,
            sendExit: sendExit,
            now: now,
          )),
    ]);
    addTearDown(container.dispose);
    return container;
  }

  Position fix(double longitude, DateTime timestamp, {double accuracy = 5}) =>
      Position(
        latitude: 0,
        longitude: longitude,
        timestamp: timestamp,
        accuracy: accuracy,
        altitude: 0,
        altitudeAccuracy: 0,
        heading: 0,
        headingAccuracy: 0,
        speed: 0,
        speedAccuracy: 0,
      );

  test('failed saves leave the existing zone state intact and can be retried',
      () async {
    FlutterSecureStorage.setMockInitialValues(const {});
    final container = create();
    final notifier = container.read(safeZoneProvider.notifier);
    expect(await notifier.addZone(first), isFalse);
    expect(container.read(safeZoneProvider).zones, isEmpty);
    FlutterSecureStorage.setMockInitialValues({});
    expect(await notifier.addZone(first), isTrue);
    expect(await notifier.setZoneEnabled(first.id, false), isTrue);
    final reopened = create();
    await reopened.read(safeZoneProvider.notifier).ready;
    final zone = reopened.read(safeZoneProvider).zones.single;
    expect(zone.latitude, 0);
    expect(zone.isActive, isFalse);
  });

  test('an unreadable record is preserved rather than overwritten', () async {
    FlutterSecureStorage.setMockInitialValues({key: 'unreadable'});
    final container = create();
    expect(await container.read(safeZoneProvider.notifier).addZone(first),
        isFalse);
    expect(await const FlutterSecureStorage().read(key: key), 'unreadable');
  });

  test('a saved zone without coordinates cannot activate or change storage',
      () async {
    const saved = '[{"id":"old-zone","name":"Missing coordinates"}]';
    FlutterSecureStorage.setMockInitialValues({key: saved});
    final container = create();
    final notifier = container.read(safeZoneProvider.notifier);
    await notifier.ready;
    expect(container.read(safeZoneProvider).zones, isEmpty);
    expect(container.read(safeZoneProvider).errorMessage,
        'Could not load saved zones.');
    expect(await notifier.addZone(first), isFalse);
    expect(await const FlutterSecureStorage().read(key: key), saved);
  });

  test('legacy coordinates at zero are valid and exit texts require opt-in',
      () {
    final saved = {'latitude': 0, 'longitude': 0};
    final zone = SafeZone.fromJson(saved, 'legacy');
    expect(zone.latitude, 0);
    expect(zone.longitude, 0);
    expect(zone.radius, 200);
    expect(zone.notifyOnExit, isFalse);
    expect(
        SafeZone.fromJson({...saved, 'notifyOnExit': true}, 'legacy')
            .notifyOnExit,
        isTrue);
    expect(() => SafeZone.fromJson({...saved, 'longitude': 181}, 'invalid'),
        throwsFormatException);
  });

  test('monitoring loss clears membership and a new fix establishes it again',
      () async {
    var stream = StreamController<Position>.broadcast();
    final initial = stream;
    addTearDown(initial.close);
    final container = create(positions: () => stream.stream);
    final notifier = container.read(safeZoneProvider.notifier);
    expect(await notifier.addZone(first), isTrue);
    await notifier.refreshMonitoring();
    final inside = Position(
      latitude: 0,
      longitude: 5,
      timestamp: DateTime.now(),
      accuracy: 5,
      altitude: 0,
      altitudeAccuracy: 0,
      heading: 0,
      headingAccuracy: 0,
      speed: 0,
      speedAccuracy: 0,
    );
    stream.add(inside);
    await Future<void>.delayed(Duration.zero);
    expect(container.read(safeZoneProvider).isInSafeZone, isTrue);
    stream.addError(StateError('location stream unavailable'));
    await Future<void>.delayed(Duration.zero);
    final paused = container.read(safeZoneProvider);
    expect(paused.currentZone, isNull);
    expect(paused.hasLocationFix, isFalse);
    expect(paused.monitoringPaused, isTrue);

    stream = StreamController<Position>.broadcast();
    addTearDown(stream.close);
    await notifier.refreshMonitoring();
    expect(container.read(safeZoneProvider).hasLocationFix, isFalse);
    stream.add(inside);
    await Future<void>.delayed(Duration.zero);
    expect(container.read(safeZoneProvider).hasLocationFix, isTrue);
    expect(container.read(safeZoneProvider).isInSafeZone, isTrue);
  });

  test('Safe Zone exit ignores uncertain, stale, and out-of-order fixes',
      () async {
    SharedPreferences.setMockInitialValues(
        {'location_mode': LocationMode.smart.index});
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final positions = StreamController<Position>.broadcast();
    addTearDown(positions.close);
    final sends = <String>[];
    final container = create(
      positions: () => positions.stream,
      now: () => DateTime(2026, 2, 1, 22),
      sendExit: (
          {required userName,
          required zoneName,
          required primaryContact}) async {
        expect(primaryContact.id, 'contact');
        sends.add(zoneName);
        return NotificationResult.ok(1);
      },
    );
    final contacts = container.read(contactsProvider.notifier);
    await contacts.addContact(const EmergencyContact(
      id: 'contact',
      name: 'Primary',
      phone: '+12025550100',
      relation: 'Friend',
    ));
    final notifier = container.read(safeZoneProvider.notifier);
    await notifier
        .addZone(first.copyWith(notifyOnExit: true, autoGuardianMode: true));
    await notifier.refreshMonitoring();
    final baseline = DateTime.now().subtract(const Duration(seconds: 20));
    Future<void> publish(double longitude, int seconds,
        {double accuracy = 5}) async {
      positions.add(fix(longitude, baseline.add(Duration(seconds: seconds)),
          accuracy: accuracy));
      await Future<void>.delayed(Duration.zero);
    }

    await publish(5.0016, 1, accuracy: 70);
    expect(container.read(safeZoneProvider).hasLocationFix, isFalse);
    await publish(5.004, 2);
    expect(sends, isEmpty);
    await publish(5, 3);
    expect(container.read(safeZoneProvider).isInSafeZone, isTrue);
    await publish(5.004, -120);
    expect(container.read(safeZoneProvider).isInSafeZone, isTrue);
    await publish(5.0019, 5, accuracy: 20);
    expect(container.read(safeZoneProvider).hasLocationFix, isFalse);
    await publish(5.004, 4);
    expect(sends, isEmpty);

    await publish(5.004, 6);
    await publish(5.0042, 7);
    expect(sends, ['Equator zone']);
    expect(container.read(locationModeProvider), LocationMode.guardian);
    expect(container.read(safeZoneProvider).isInSafeZone, isFalse);
  });

  testWidgets(
      'Smart starts at night and pauses at dawn, in Ghost, and while hidden',
      (tester) async {
    var now = DateTime(2026, 2, 1, 21, 59, 58);
    final positions = StreamController<Position>.broadcast();
    final container = create(positions: () => positions.stream, now: () => now);
    final settings = container.read(locationModeProvider.notifier);
    final zones = container.read(safeZoneProvider.notifier);
    SafeZoneState state() => container.read(safeZoneProvider);
    try {
      expect(await settings.setLocationMode(LocationMode.smart), isTrue);
      expect(await zones.addZone(first), isTrue);
      await tester.pump();
      expect(state().pausedByLocationMode, isTrue);
      expect(positions.hasListener, isFalse);

      now = DateTime(2026, 2, 1, 22);
      await tester.pump(const Duration(seconds: 2));
      expect(positions.hasListener, isTrue);
      positions.add(fix(5, DateTime.now()));
      await tester.pump();
      expect(state().isInSafeZone, isTrue);

      now = DateTime(2026, 2, 2, 6);
      await tester.pump(const Duration(seconds: 61));
      await tester.pump();
      expect(state().pausedByLocationMode, isTrue);
      expect(state().isInSafeZone, isFalse);
      expect(positions.hasListener, isFalse);

      expect(await settings.setLocationMode(LocationMode.guardian), isTrue);
      await tester.pump();
      expect(positions.hasListener, isTrue);
      zones.setForeground(false);
      await tester.pump();
      expect(positions.hasListener, isFalse);
      zones.setForeground(true);
      await tester.pump();
      expect(positions.hasListener, isTrue);

      final ghost = settings.setLocationMode(LocationMode.ghost);
      final automatic = settings.setLocationMode(LocationMode.guardian,
          onlyFrom: LocationMode.smart);
      expect(await ghost, isTrue);
      expect(await automatic, isFalse);
      await tester.pump();
      expect(state().pausedByLocationMode, isTrue);
      expect(positions.hasListener, isFalse);
    } finally {
      await positions.close();
    }
  });
}
