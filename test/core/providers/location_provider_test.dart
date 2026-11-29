import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:guardian/core/providers/location_provider.dart';

void main() {
  test('Opening a map can read location state without requesting a fix',
      () async {
    var calls = 0;
    final result = Completer<Position?>();
    final notifier = LocationNotifier(getLocation: () {
      calls++;
      return result.future;
    });
    addTearDown(notifier.dispose);
    expect(notifier.state.hasLocation, isFalse);
    expect(calls, 0);

    final first = notifier.refreshLocation();
    expect(notifier.refreshLocation(), same(first));
    expect(calls, 1);
    result.complete(null);
    expect(await first, isNull);
    expect(notifier.state.isLoading, isFalse);
  });

  test('A late fix is discarded when the location provider is replaced',
      () async {
    final result = Completer<Position?>();
    final notifier = LocationNotifier(getLocation: () => result.future);
    final pending = notifier.refreshLocation();
    notifier.dispose();
    result.complete(Position(
      latitude: 1,
      longitude: 2,
      timestamp: DateTime.now(),
      accuracy: 4,
      altitude: 0,
      altitudeAccuracy: 0,
      heading: 0,
      headingAccuracy: 0,
      speed: 0,
      speedAccuracy: 0,
    ));
    expect(await pending, isNull);
  });
}
