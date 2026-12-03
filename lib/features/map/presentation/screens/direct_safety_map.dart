import 'dart:async';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:go_router/go_router.dart';
import 'package:guardian/app/routes.dart';
import 'package:guardian/core/providers/auth_provider.dart';
import 'package:guardian/core/providers/location_provider.dart';
import 'package:guardian/core/services/guardian_backend.dart';
import 'package:latlong2/latlong.dart';
import 'package:url_launcher/url_launcher.dart';

final _coverageProvider = FutureProvider.autoDispose((ref) async {
  final owner = ref.watch(currentUserProvider.select((user) => user?.uid));
  if (owner == null) return (enabled: false, places: <Map<String, dynamic>>[]);
  var disposed = false;
  Timer? expiry;
  ref.onDispose(() {
    disposed = true;
    expiry?.cancel();
  });
  final response = await GuardianBackend.callable(
    'staffedPlaces',
    HttpsCallableOptions(timeout: const Duration(seconds: 8)),
  ).call<Map<String, dynamic>>(
      {'action': 'mapCoverage', 'expectedOwner': owner});
  final places = (response.data['places'] as List? ?? const [])
      .whereType<Map>()
      .map((value) => Map<String, dynamic>.from(value))
      .where((place) {
    final latitude = place['latitude'];
    final longitude = place['longitude'];
    return latitude is num &&
        longitude is num &&
        latitude.isFinite &&
        longitude.isFinite &&
        latitude.abs() <= 85 &&
        longitude.abs() <= 180;
  }).toList();
  if (!disposed && places.any((place) => place['onDuty'] == true)) {
    expiry = Timer(const Duration(minutes: 1), ref.invalidateSelf);
  }
  return (enabled: response.data['enabled'] == true, places: places);
});

class DirectSafetyMap extends ConsumerStatefulWidget {
  const DirectSafetyMap({super.key, required this.openDirections});

  final VoidCallback openDirections;

  @override
  ConsumerState<DirectSafetyMap> createState() => _DirectSafetyMapState();
}

class _DirectSafetyMapState extends ConsumerState<DirectSafetyMap> {
  static const _tileUrl = String.fromEnvironment('GUARDIAN_MAP_TILE_URL',
      defaultValue: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png');
  final _map = MapController();
  LatLng? _position;
  bool _locating = false;
  bool _tileError = false;
  bool _moved = false;

  @override
  void dispose() {
    _map.dispose();
    super.dispose();
  }

  void _showPosition(Position fix, {bool move = true}) {
    if (!mounted ||
        !fix.latitude.isFinite ||
        !fix.longitude.isFinite ||
        fix.latitude.abs() > 85 ||
        fix.longitude.abs() > 180) return;
    final position = LatLng(fix.latitude, fix.longitude);
    setState(() => _position = position);
    if (move) _map.move(position, 14);
  }

  Future<void> _centerIfPermitted() async {
    try {
      final permission = await Geolocator.checkPermission();
      if (permission != LocationPermission.always &&
          permission != LocationPermission.whileInUse) return;
      final fix = await Geolocator.getCurrentPosition(
        locationSettings:
            const LocationSettings(timeLimit: Duration(seconds: 7)),
      );
      _showPosition(fix, move: !_moved);
    } catch (_) {
      // Pan and zoom still work without a location fix.
    }
  }

  Future<void> _locate() async {
    _moved = true;
    setState(() => _locating = true);
    final fix = await ref.read(locationProvider.notifier).refreshLocation();
    if (!mounted) return;
    setState(() => _locating = false);
    if (fix != null) {
      _showPosition(fix);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text(
                'Location unavailable. You can still move around the map.')),
      );
    }
  }

  void _showPlace(Map<String, dynamic> place) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) => Padding(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
        child: SafeArea(
          child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(place['name'] as String,
                    style: Theme.of(context).textTheme.titleLarge),
                const SizedBox(height: 8),
                Text('${place['entrance']} · ${place['hours']}'),
                Text(place['onDuty'] == true
                    ? 'Staff roster on duty. Ask the desk to confirm.'
                    : 'No active staff roster confirmed.'),
                TextButton(
                  onPressed: () {
                    Navigator.pop(context);
                    this.context.push(Routes.staffedPlaces);
                  },
                  child: const Text('Open staffed places'),
                ),
              ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final coverage = ref.watch(_coverageProvider);
    final places = coverage.isLoading || coverage.hasError
        ? const <Map<String, dynamic>>[]
        : coverage.valueOrNull?.places ?? const <Map<String, dynamic>>[];
    final coverageText = coverage.when(
      skipLoadingOnRefresh: false,
      data: (value) => !value.enabled
          ? 'Nearby coverage unavailable here'
          : value.places.isEmpty
              ? 'No verified staffed places listed'
              : 'Storefront pins show verified public desks',
      error: (_, __) => 'Nearby coverage could not be verified',
      loading: () => 'Checking verified staffed places…',
    );
    return Scaffold(
      appBar: AppBar(title: const Text('Safety Map'), actions: [
        IconButton(
          tooltip: 'Verified staffed places',
          icon: const Icon(Icons.storefront_outlined),
          onPressed: () => context.push(Routes.staffedPlaces),
        ),
        IconButton(
          tooltip: 'Use my location',
          onPressed: _locating ? null : _locate,
          icon: const Icon(Icons.my_location),
        ),
      ]),
      body: Column(children: [
        Expanded(
          child: FlutterMap(
            mapController: _map,
            options: MapOptions(
              initialCenter: const LatLng(22.5, 79),
              initialZoom: 4,
              minZoom: 3,
              maxZoom: 19,
              onMapReady: () => unawaited(_centerIfPermitted()),
              onPositionChanged: (_, gesture) {
                if (gesture) _moved = true;
              },
            ),
            children: [
              TileLayer(
                urlTemplate: _tileUrl,
                userAgentPackageName: 'com.company.guardian',
                panBuffer: 0,
                errorTileCallback: (_, __, ___) {
                  if (!_tileError && mounted) {
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (mounted && !_tileError)
                        setState(() => _tileError = true);
                    });
                  }
                },
              ),
              MarkerLayer(markers: [
                if (_position != null)
                  Marker(
                      point: _position!,
                      child: const Tooltip(
                          message: 'Your location',
                          child: Icon(Icons.my_location, color: Colors.blue))),
                for (final place in places)
                  Marker(
                    point: LatLng((place['latitude'] as num).toDouble(),
                        (place['longitude'] as num).toDouble()),
                    width: 44,
                    height: 44,
                    child: Material(
                      shape: const CircleBorder(),
                      color: Theme.of(context).colorScheme.surface,
                      child: IconButton(
                        tooltip:
                            '${place['name']} · ${place['onDuty'] == true ? 'Staff roster on duty' : 'No staff roster confirmed'}',
                        color: place['onDuty'] == true
                            ? Theme.of(context).colorScheme.primary
                            : Theme.of(context).colorScheme.onSurfaceVariant,
                        onPressed: () => _showPlace(place),
                        icon: const Icon(Icons.storefront),
                      ),
                    ),
                  ),
              ]),
              SimpleAttributionWidget(
                source: const Text('OpenStreetMap contributors'),
                onTap: () =>
                    launchUrl(Uri.https('www.openstreetmap.org', '/copyright')),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          child: Row(children: [
            Expanded(
                child: Text(_tileError
                    ? 'Some map tiles did not load. $coverageText'
                    : coverageText)),
            IconButton(
                tooltip: 'Refresh nearby coverage',
                onPressed: () => ref.invalidate(_coverageProvider),
                icon: const Icon(Icons.refresh)),
            IconButton(
                tooltip: 'Walking directions',
                onPressed: widget.openDirections,
                icon: const Icon(Icons.directions_walk)),
          ]),
        ),
      ]),
    );
  }
}
