import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:guardian/core/providers/auth_provider.dart';
import 'package:guardian/core/services/location_service.dart';

class LocationState {
  const LocationState({this.position, this.isLoading = false});

  final Position? position;
  final bool isLoading;

  bool get hasLocation => position != null;

  String get displayCoordinates {
    final fix = position;
    if (fix == null) return 'Location unavailable';
    return '${fix.latitude.toStringAsFixed(6)}, ${fix.longitude.toStringAsFixed(6)}';
  }
}

class LocationNotifier extends StateNotifier<LocationState> {
  LocationNotifier({Future<Position?> Function()? getLocation})
      : _getLocation = getLocation ?? LocationService.getCurrentLocation,
        super(const LocationState());

  final Future<Position?> Function() _getLocation;
  Future<Position?>? _pending;

  Future<Position?> refreshLocation() => _pending ??= _locate();

  Future<Position?> _locate() async {
    state = LocationState(position: state.position, isLoading: true);
    try {
      final position = await Future<Position?>.sync(_getLocation);
      if (!mounted) return null;
      state = LocationState(position: position);
      return position;
    } catch (_) {
      if (mounted) state = const LocationState();
      return null;
    } finally {
      _pending = null;
    }
  }
}

final locationProvider =
    StateNotifierProvider<LocationNotifier, LocationState>((ref) {
  ref.watch(currentUserProvider.select((user) => user?.uid));
  return LocationNotifier();
});

final currentPositionProvider = Provider<Position?>((ref) {
  return ref.watch(locationProvider.select((state) => state.position));
});
