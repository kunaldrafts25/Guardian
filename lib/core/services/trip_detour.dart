import 'dart:convert';
import 'dart:math' as math;

import 'package:geolocator/geolocator.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';

class TripDetour {
  TripDetour(List<LatLng> route) : _route = List.unmodifiable(route);

  final List<LatLng> _route;
  DateTime? _previous;
  DateTime? _awaySince;
  int _awayFixes = 0;

  static List<LatLng>? parseRoute(String input) {
    if (input.length > 120000) return null;
    try {
      final data = jsonDecode(input);
      if (data is! Map || data['type'] != 'LineString') return null;
      final coordinates = data['coordinates'];
      if (coordinates is! List ||
          coordinates.length < 2 ||
          coordinates.length > 2500) {
        return null;
      }
      final route = <LatLng>[];
      for (final point in coordinates) {
        if (point is! List || point.length < 2) return null;
        final longitude = point[0];
        final latitude = point[1];
        if (longitude is! num ||
            latitude is! num ||
            !longitude.isFinite ||
            !latitude.isFinite ||
            longitude.abs() > 180 ||
            latitude.abs() > 90) {
          return null;
        }
        route.add(LatLng(latitude.toDouble(), longitude.toDouble()));
      }
      if (route.every((point) => point == route.first)) return null;
      return route;
    } on FormatException {
      return null;
    }
  }

  bool observe(Position fix, DateTime now) {
    final age = now.difference(fix.timestamp);
    if (_route.length < 2 ||
        !fix.latitude.isFinite ||
        !fix.longitude.isFinite ||
        fix.latitude.abs() > 90 ||
        fix.longitude.abs() > 180 ||
        !fix.accuracy.isFinite ||
        fix.accuracy <= 0 ||
        fix.accuracy > 35 ||
        age < const Duration(seconds: -2) ||
        age > const Duration(seconds: 20)) {
      _reset();
      return false;
    }
    final previous = _previous;
    if (previous != null) {
      final gap = fix.timestamp.difference(previous);
      if (gap < const Duration(seconds: 4)) return false;
      if (gap > const Duration(seconds: 25)) _reset();
    }
    _previous = fix.timestamp;
    if (_nearRoute(fix)) {
      _reset();
      return false;
    }
    _awaySince ??= fix.timestamp;
    _awayFixes++;
    return _awayFixes >= 3 &&
        fix.timestamp.difference(_awaySince!) >= const Duration(seconds: 20);
  }

  void _reset() {
    _awayFixes = 0;
    _awaySince = null;
  }

  bool _nearRoute(Position fix) {
    const metresPerDegree = 111195.0;
    final east = metresPerDegree * math.cos(fix.latitude * math.pi / 180);
    (double, double) project(LatLng point) => (
          ((point.longitude - fix.longitude + 540) % 360 - 180) * east,
          (point.latitude - fix.latitude) * metresPerDegree,
        );
    final threshold = 120 + fix.accuracy;
    var (ax, ay) = project(_route.first);
    for (final point in _route.skip(1)) {
      final (bx, by) = project(point);
      final dx = bx - ax;
      final dy = by - ay;
      final length = dx * dx + dy * dy;
      final fraction =
          length == 0 ? 0.0 : (-(ax * dx + ay * dy) / length).clamp(0.0, 1.0);
      final x = ax + fraction * dx;
      final y = ay + fraction * dy;
      if (x * x + y * y <= threshold * threshold) return true;
      ax = bx;
      ay = by;
    }
    return false;
  }
}
