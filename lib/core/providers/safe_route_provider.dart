/*
 * Guardian 2.0 - Women's Safety App
 * © 2025 All Rights Reserved - Kunal Singh
 *
 * Safe Route Provider - Route navigation with Google Directions API
 */

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:guardian/core/providers/auth_provider.dart';
import 'package:guardian/core/services/maps_service.dart';

/// Route information
class RouteInfo {
  final List<LatLng> polylinePoints;
  final String distance;
  final String duration;
  final String startAddress;
  final String endAddress;
  final List<String> steps;
  final List<String> warnings;

  const RouteInfo({
    required this.polylinePoints,
    required this.distance,
    required this.duration,
    required this.startAddress,
    required this.endAddress,
    this.steps = const [],
    this.warnings = const [],
  });
}

/// Safe route state
class SafeRouteState {
  final bool isLoading;
  final RouteInfo? currentRoute;
  final String? errorMessage;
  final LatLng? origin;
  final LatLng? destination;
  final String? destinationName;

  const SafeRouteState({
    this.isLoading = false,
    this.currentRoute,
    this.errorMessage,
    this.origin,
    this.destination,
    this.destinationName,
  });

  SafeRouteState copyWith({
    bool? isLoading,
    RouteInfo? currentRoute,
    String? errorMessage,
    LatLng? origin,
    LatLng? destination,
    String? destinationName,
  }) {
    return SafeRouteState(
      isLoading: isLoading ?? this.isLoading,
      currentRoute: currentRoute ?? this.currentRoute,
      errorMessage: errorMessage,
      origin: origin ?? this.origin,
      destination: destination ?? this.destination,
      destinationName: destinationName ?? this.destinationName,
    );
  }

  bool get hasRoute => currentRoute != null;
}

/// Safe route notifier
class SafeRouteNotifier extends StateNotifier<SafeRouteState> {
  SafeRouteNotifier() : super(const SafeRouteState());

  int _request = 0;

  Future<void> fetchRoute({
    required Future<LatLng?> Function() findOrigin,
    required LatLng destination,
    String? destinationName,
  }) async {
    final id = ++_request;
    state = SafeRouteState(
      isLoading: true,
      destination: destination,
      destinationName: destinationName,
    );
    try {
      final origin = await findOrigin();
      if (!mounted || _request != id) return;
      if (origin == null) {
        state = state.copyWith(
          isLoading: false,
          errorMessage:
              'Guardian could not find your starting location. Open Google Maps to choose one.',
        );
        return;
      }
      state = state.copyWith(origin: origin);
      final data =
          await MapsService.getDirections(origin, destination, mode: 'walking');
      if (data == null) throw StateError('No walking route available');
      final route = data['routes'][0];
      final leg = route['legs'][0];
      final info = RouteInfo(
        polylinePoints:
            MapsService.decodePolyline(route['overview_polyline']['points']),
        distance: leg['distance']['text'],
        duration: leg['duration']['text'],
        startAddress: leg['start_address'],
        endAddress: leg['end_address'],
        steps: (leg['steps'] as List)
            .map((step) => (step['html_instructions'] as String)
                .replaceAll(RegExp(r'<[^>]*>'), ''))
            .toList(),
        warnings: (route['warnings'] as List? ?? const [])
            .whereType<String>()
            .toList(),
      );
      if (mounted && _request == id)
        state = state.copyWith(currentRoute: info, isLoading: false);
    } catch (e) {
      if (mounted && _request == id) {
        state = state.copyWith(
            isLoading: false,
            errorMessage:
                'Route preview unavailable. Open Google Maps for directions.');
      }
    }
  }

  /// Clear current route
  void clearRoute() {
    state = const SafeRouteState();
    ++_request;
  }
}

/// Safe route provider
final safeRouteProvider =
    StateNotifierProvider<SafeRouteNotifier, SafeRouteState>((ref) {
  final notifier = SafeRouteNotifier();
  ref.listen(currentUserProvider.select((user) => user?.uid), (_, __) {
    notifier.clearRoute();
  });
  return notifier;
});

/// Current route polyline provider (for map display)
final routePolylinesProvider = Provider<Set<Polyline>>((ref) {
  final routeState = ref.watch(safeRouteProvider);

  if (!routeState.hasRoute) {
    return {};
  }

  return {
    Polyline(
      polylineId: const PolylineId('safe_route'),
      points: routeState.currentRoute!.polylinePoints,
      color: const Color(0xFF4CAF50), // Green for safe route
      width: 5,
      patterns: [
        PatternItem.dash(20),
        PatternItem.gap(10),
      ],
    ),
  };
});

/// Route markers provider (start and end)
final routeMarkersProvider = Provider<Set<Marker>>((ref) {
  final routeState = ref.watch(safeRouteProvider);

  if (!routeState.hasRoute) {
    return {};
  }

  final points = routeState.currentRoute!.polylinePoints;
  if (points.isEmpty) return {};

  return {
    Marker(
      markerId: const MarkerId('route_start'),
      position: points.first,
      icon: BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueGreen),
      infoWindow: InfoWindow(
        title: 'Start',
        snippet: routeState.currentRoute!.startAddress,
      ),
    ),
    Marker(
      markerId: const MarkerId('route_end'),
      position: points.last,
      icon: BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueRed),
      infoWindow: InfoWindow(
        title: routeState.destinationName ?? 'Destination',
        snippet: routeState.currentRoute!.duration,
      ),
    ),
  };
});
