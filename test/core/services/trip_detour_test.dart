import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:guardian/core/services/trip_detour.dart';

void main() {
  final initial = DateTime.utc(2026, 12, 1);
  Position fix(int seconds, double latitude, {double accuracy = 10}) =>
      Position(
        latitude: latitude,
        longitude: 72.88,
        timestamp: initial.add(Duration(seconds: seconds)),
        accuracy: accuracy,
        altitude: 0,
        altitudeAccuracy: 0,
        heading: 0,
        headingAccuracy: 0,
        speed: 0,
        speedAccuracy: 0,
      );

  TripDetour detector() =>
      TripDetour(const [LatLng(19.08, 72.875), LatLng(19.08, 72.885)]);

  test('loads a local LineString in longitude-latitude order', () {
    expect(
      TripDetour.parseRoute(
        '{"type":"LineString","coordinates":[[72.875,19.08],[72.885,19.08]]}',
      ),
      const [LatLng(19.08, 72.875), LatLng(19.08, 72.885)],
    );
    expect(
        TripDetour.parseRoute(
            '{"type":"LineString","coordinates":[[181,0],[2,3]]}'),
        isNull);
    expect(TripDetour.parseRoute('[]'), isNull);
  });

  test('a detour needs three consistent fixes spanning twenty seconds', () {
    final trip = detector();
    for (final (seconds, wanted) in [(0, false), (10, false), (20, true)]) {
      final sample = fix(seconds, 19.085);
      expect(trip.observe(sample, sample.timestamp), wanted);
    }
  });

  test('drift, poor accuracy, a stale fix and a tunnel break the sequence', () {
    final trip = detector();
    for (final sample in [
      fix(0, 19.085),
      fix(10, 19.0808),
      fix(20, 19.085),
      fix(30, 19.086, accuracy: 90),
      fix(40, 19.085),
      fix(90, 19.085),
      fix(100, 19.085),
    ]) {
      expect(trip.observe(sample, sample.timestamp), isFalse);
    }
    final stale = fix(110, 19.085);
    expect(trip.observe(stale, stale.timestamp.add(const Duration(minutes: 1))),
        isFalse);
  });
}
